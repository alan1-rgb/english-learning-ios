import Foundation
import Combine

/// 阅读进度与音频状态分开：没有音频也能选择句子、恢复阅读位置并保存。
@MainActor
final class LessonModel: ObservableObject {
    @Published private(set) var lesson: LessonDetail?
    @Published private(set) var media: LessonMedia?
    /// 是否已收到 `/lessons/{id}/media` 的明确结果（有媒体、断网回落命中或确认无媒体）；查询失败时为 false，防误触发 TTS。
    @Published private(set) var hasResolvedMedia = false
    /// 标记当前正文是否来自断网回落的本机离线缓存（供阅读页顶部展示轻量离线提示）。
    @Published private(set) var isOfflineSnapshot = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingAudio = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var audioErrorMessage: String?
    @Published private(set) var currentSentenceIndex = 0
    @Published private(set) var highlightedSentenceIndex: Int?
    /// 当前音频播放毫秒位置（仅供进度保存、单句循环边界计算与单测读取）：
    /// 全仓库没有任何 SwiftUI 视图直接渲染 `LessonModel.positionMs`（时间标签直接观察 audio），
    /// 去掉 `@Published` 可避免每 250ms 播放 tick 无意义重绘整棵 `LessonReaderContent` 视图树。
    private(set) var positionMs = 0
    @Published private(set) var completed = false
    // completed 立即保留用户意图；另外两项区分保存中和待重试，避免把网络失败伪装成已同步。
    @Published private(set) var isSavingCompletion = false
    @Published private(set) var completionErrorMessage: String?
    // 只有手动标记得到确认才给出撤销机会；提示任务与循环提示互不取消。
    @Published private(set) var showsCompletionUndo = false
    private var undoTimer: Task<Void, Never>?
    var completedAt: Date? { saver.completedAt }
    private(set) var completionTarget = true
    private var audioSentenceEndMs: Int?
    // 服务端允许句子时间重叠，单靠时间反查会总是命中较早一句；显式记住循环句的身份。
    private var audioLoopSentenceIndex: Int?
    @Published private(set) var isActive = false
    /// 记录本次激活时的自动下一句偏好，供正文与音频并行返回后同步句末边界。
    private var currentAutoNext = true

    /// 是否已确认本课无原音频、需要按需查询 TTS 能力（有原音频或媒体查询失败时为 false）。
    var shouldRefreshTTSCapability: Bool {
        isActive && lesson != nil && hasResolvedMedia && media == nil && audioErrorMessage == nil
    }

    /// 正文与媒体探测是否已启动/就绪，可安全错峰发起低优先级的跟读与 AI 例句能力查询。
    var isReadyForSecondaryCapabilities: Bool {
        isActive && lesson != nil && (audio.isReady || hasResolvedMedia || audioErrorMessage != nil)
    }

    let audio = LessonAudioPlayer()
    let reading: TTSReadingModel
    let speaking: LessonSpeakingModel
    // 例句使用独立朗读模型，不走课文的 onSentenceChange，避免把例句序号写成阅读进度。
    let examples: ExamplesModel
    // 全课只持有一个讲解目标；切句或离页时统一取消，避免流式结果落到错误的句子下。
    let explanation: LessonExplanationModel
    let lessonId: String
    private let service: LessonsService
    private let saver: LessonProgressSaver
    // 页面退出后即使下载已经返回，也不能安装播放器或触发自动定位。
    private var audioTask: Task<Void, Never>?
    private var audioGeneration = UUID()
    private var playWhenAudioReady = false
    private var readingObservation: AnyCancellable?
    private var speakingObservation: AnyCancellable?
    // 重新激活可与上一次正文 GET 交错；保存任务及代次，等旧读取收尾后再开始新读取。
    private var loadTask: Task<Void, Never>?
    private var activationGeneration = UUID()

    /// UI 直接观察 audio 的循环模式；此处只计算当前句是否能形成有效循环区间。
    /// 媒体尚未就绪时先验证字幕，就绪后还要排除落在文件时长之外的句子。
    var sentenceLoopUnavailable: Bool {
        guard audio.loopMode == .sentence else { return false }
        guard let sentence = selectedSentence, let range = LessonAudioRange(sentence: sentence) else { return true }
        return audio.isReady && range.clamped(to: audio.durationMs) == nil
    }

    private var selectedSentence: LessonSentence? {
        guard let lesson = lesson, lesson.sentences.indices.contains(currentSentenceIndex) else { return nil }
        return lesson.sentences[currentSentenceIndex]
    }

    /// 模式切换先暂停并采样，再安装新边界；原先暂停的播放器不会因为切换模式而开播。
    /// 单句模式优先于 autoNext，离开单句模式后恢复用户原来的自动下一句偏好。
    func cycleLoopMode(autoNext: Bool) {
        guard isActive, media != nil, audio.isReady else { return }
        setLoopMode(audio.loopMode.next, autoNext: autoNext)
    }

    /// 显式切换循环模式并安全重建时间轴边界（供设置页单句循环开关同步与三态循环按钮共用）。
    func setLoopMode(_ mode: LessonLoopMode, autoNext: Bool) {
        guard audio.loopMode != mode else { return }
        guard isActive, media != nil, audio.isReady else {
            // 媒体未就绪时仅记录目标模式；后续 activate / startAudioLoading 会自动按此模式安装边界。
            audio.setLoopMode(mode)
            return
        }
        let shouldPlay = audio.wantsPlayback
        audio.pause()
        audio.setLoopMode(mode)
        setLoopSentence(at: currentSentenceIndex)
        playWhenAudioReady = false
        guard !sentenceLoopUnavailable else {
            audioSentenceEndMs = nil
            return
        }
        audioSentenceEndMs = audio.loopMode == .sentence || !autoNext ? selectedSentence?.endMs : nil
        // 无时间轴且已经暂停时仅切偏好，即使 autoNext=true 也不定位到上次音频位置覆盖阅读选句。
        // 正在连续播放且碰到时间轴间隙时仍可切换整篇模式，原有播放意图继续有效。
        let hasPlayableSentence = selectedSentence.flatMap {
            LessonAudioRange(sentence: $0)?.clamped(to: audio.durationMs)
        } != nil
        guard hasPlayableSentence || (autoNext && shouldPlay) else { return }
        audio.seek(to: positionMs, play: shouldPlay, endMs: audioSentenceEndMs)
    }

    private func setLoopSentence(at index: Int?) {
        guard let index = index, let lesson = lesson, lesson.sentences.indices.contains(index) else {
            audioLoopSentenceIndex = nil
            audio.setLoopSentence(nil)
            return
        }
        audioLoopSentenceIndex = index
        audio.setLoopSentence(lesson.sentences[index])
    }

    init(lessonId: String, service: LessonsService, reading: TTSReadingModel? = nil) {
        self.lessonId = lessonId
        self.service = service
        self.reading = reading ?? TTSReadingModel(service: service.ttsService)
        speaking = service.speakingModel(lessonId: lessonId)
        examples = ExamplesModel(service: service.examplesService)
        explanation = LessonExplanationModel(service: service.explanationService)
        saver = service.progressSaver(lessonId: lessonId)
        // ObservableObject 不会自动转发子对象通知；转发后句子按钮才能随能力状态刷新。
        readingObservation = self.reading.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        audio.onPositionChange = { [weak self] milliseconds in
            self?.updatePlaybackPosition(milliseconds)
        }
        // 原音频具有优先权；无论通过播放键还是 seek 自动开播，都先取消 TTS。
        audio.onWillPlay = { [weak self] in
            self?.reading.stop()
            self?.examples.reading.stop()
            self?.speaking.suspend()
        }
        // 录音、录音回放、原音频和 TTS 共用系统音频会话，开始前必须停止其他声音来源。
        speakingObservation = speaking.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        self.reading.onSentenceChange = { [weak self] index in
            // 半屏期间正文位置冻结；打开半屏时 stop() 发出的 nil 也不能清掉原高亮。
            guard let self = self, self.isActive, !self.audio.isPlaying,
                  self.speaking.target == nil else { return }
            self.highlightedSentenceIndex = index
            if let index = index {
                self.currentSentenceIndex = index
                self.scheduleProgress()
            }
        }
    }

    func activate(autoNext: Bool = true) async {
        guard !isActive else { return }
        service.activateReader(self)
        isActive = true
        currentAutoNext = autoNext
        // 跟读草稿跨页面共享，但音频回调必须属于当前活动页面，不能由构造顺序决定。
        speaking.onWillUseAudio = { [weak self] in
            self?.playWhenAudioReady = false
            self?.reading.stop()
            self?.examples.reading.stop()
            self?.audio.pause()
        }
        // 另一入口可能刚保存进度或获取了新版正文；重入先清掉旧快照并重新读取。
        // 网络失败时不允许旧页面继续回写旧进度，也不以旧快照覆盖本机历史。
        lesson = nil
        media = nil
        hasResolvedMedia = false
        isOfflineSnapshot = false
        audioErrorMessage = nil
        audioSentenceEndMs = nil
        currentSentenceIndex = 0
        highlightedSentenceIndex = nil
        positionMs = 0

        // 核心链并行：GET /lessons/{id}/media 仅依赖 lessonId，无需等待 saver.flush() 或正文 GET 返回，
        // 立即启动音频媒体查询及流式/缓存准备，与正文详情加载并行推进，立省一个完整 RTT。
        startAudioLoading()
        await load()
        guard isActive else { return }
        if let lesson = lesson {
            // 正文返回后把服务端恢复的进度、单句循环范围与句末边界同步给播放器。
            syncRestoredPlaybackBoundaries(for: lesson, autoNext: autoNext)
            // 等待本轮异步音频准备任务收尾，保持既有 activate() 契约。
            if let audioTask = audioTask { await audioTask.value }
        } else {
            // 正文加载失败（例如 401/403/404 或断网且无正文缓存）：取消并行音频任务并等待收尾，
            // 既避免暴露孤立播放控件，也不残留后台请求任务。
            let pendingAudio = audioTask
            cancelAudioLoadingAndReset()
            await pendingAudio?.value
        }
    }

    /// 按需刷新 TTS 朗读能力：仅在确认无原音频时查询 `/api/v1/tts/status`，有原音频课文直接跳过。
    func refreshTTSCapabilityIfNeeded() async {
        guard shouldRefreshTTSCapability else { return }
        await reading.refreshCapability()
    }

    /// 将正文加载后恢复出的播放位置、单句循环范围与句末边界同步给播放器：
    /// - 音频尚未就绪：仅刷新目标位置与句末，等 readyToPlay 一次性落位；
    /// - 音频已先就绪且目标位置 > 0：立刻补做一次精确 seek。
    private func syncRestoredPlaybackBoundaries(for lesson: LessonDetail, autoNext: Bool) {
        // 若本轮音频加载已经失败并复位，不重新把句子范围写回失败播放器；等用户显式重试时重建。
        guard audioErrorMessage == nil else { return }
        // 恢复时同时参考服务端保存的句子索引，区分“上一句已读完”和“下一句刚开始”。
        // 关闭自动下一句且位置仍在该句闭区间内时，重新安装句末边界。
        audioSentenceEndMs = nil
        // 同页返回保留循环偏好，但范围必须来自本次重新读取的正文，不能沿用旧版本时间轴。
        setLoopSentence(at: currentSentenceIndex)
        if audio.loopMode == .sentence || !autoNext, lesson.sentences.indices.contains(currentSentenceIndex) {
            let sentence = lesson.sentences[currentSentenceIndex]
            if sentence.hasTiming, let start = sentence.startMs, let end = sentence.endMs,
               (start...end).contains(positionMs) {
                audioSentenceEndMs = end
            }
        }
        audio.applyRestoredPlaybackTarget(positionMs: positionMs, endMs: audioSentenceEndMs)
    }

    private func cancelAudioLoadingAndReset() {
        playWhenAudioReady = false
        audioGeneration = UUID()
        audioTask?.cancel()
        audioTask = nil
        isLoadingAudio = false
        hasResolvedMedia = false
        media = nil
        audioErrorMessage = nil
        audio.reset()
    }

    func load() async {
        let generation = activationGeneration
        if let pending = loadTask {
            await pending.value
            // 同一次激活的重复触发共用结果；只有旧代次被取消、正文仍为空才继续读取。
            if lesson != nil { return }
        }
        guard isActive, generation == activationGeneration else { return }
        let task = Task { await self.performLoad(generation: generation) }
        loadTask = task
        await task.value
    }

    private func performLoad(generation: UUID) async {
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            loadTask = nil
        }
        do {
            // 返回目录后立刻重进，先等上一次退出保存，再读取服务器的恢复位置。
            await saver.flush()
            try Task.checkCancellation()
            // 主动打开课文阅读页走 O2 写穿与仅网络错误回落路径（与首页只读预览严格隔离）。
            let opened = try await service.openLesson(id: lessonId)
            try Task.checkCancellation()
            guard isActive, generation == activationGeneration else { return }
            let lesson = opened.lesson
            // 刷新正文时丢弃旧版本的例句目标和请求，不让历史句子结果附到新正文上。
            examples.close()
            explanation.close()
            self.lesson = lesson
            self.isOfflineSnapshot = opened.isOfflineFallback
            // 记录脱敏面包屑（绝不包含课文 ID 或标题），便于主线程挂死看门狗定位卡死现场。
            CrashLogStore.shared.recordBreadcrumb("lesson:open")
            // 正文成功打开后立即写历史；失败或离页的请求不会制造虚假的浏览记录。
            service.recordOpened(lesson)
            let progress = lesson.restoredProgress
            clearCompletionUndo()
            isSavingCompletion = false
            saver.restore(progress, offline: opened.isOfflineFallback)
            currentSentenceIndex = progress.sentenceIndex
            positionMs = progress.positionMs
            completed = progress.completed
            completionErrorMessage = nil
            highlightedSentenceIndex = lesson.sentences.isEmpty ? nil : currentSentenceIndex
            // 第一时间把恢复进度与句末边界同步给正在并行加载（或已先就绪）的音频播放器。
            syncRestoredPlaybackBoundaries(for: lesson, autoNext: currentAutoNext)
        } catch is CancellationError {
            // 离开页面不弹错误；保留为空，下次进入重新获取。
        } catch {
            guard isActive, generation == activationGeneration else { return }
            errorMessage = "课文加载失败，请重试。"
        }
    }

    func retry() async {
        await load()
        if lesson != nil, isActive { startAudioLoading() }
    }

    func retryAudio() {
        guard isActive else { return }
        startAudioLoading()
    }

    /// 菜单取消和提示里的撤销都传 false。失败后保留原目标，重试不再对它取反。
    /// 不暂停、不 seek：采集当前阅读位置即可，不能把播放头拉回标记完成时的旧位置。
    func markCompleted(_ target: Bool = true) async {
        guard isActive, !isLoading, !isSavingCompletion,
              completed != target || completionErrorMessage != nil,
              let lesson = lesson, lesson.sentences.indices.contains(currentSentenceIndex) else { return }
        clearCompletionUndo()
        completionTarget = target
        completed = target
        scheduleProgress()
        await confirmCompletion(target, manual: true, version: lesson.version, generation: activationGeneration)
    }

    private func confirmCompletion(_ target: Bool, manual: Bool, version: Int, generation: UUID) async {
        guard isActive, activationGeneration == generation, lesson?.version == version else { return }
        isSavingCompletion = true
        completionErrorMessage = nil
        let saved = await saver.flushCompletion(target)
        // 同一页面也可能退出后重新激活；旧请求可以完成保存，但不能给新页面弹提示。
        guard isActive, activationGeneration == generation, lesson?.version == version else { return }
        isSavingCompletion = false
        guard saved else {
            completionErrorMessage = "完成状态尚未同步，请重试；若正文已更新，请刷新课文后重新标记。"
            return
        }
        guard manual, target, !Task.isCancelled else { return }
        showsCompletionUndo = true
        undoTimer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            self?.showsCompletionUndo = false
        }
    }

    private func clearCompletionUndo() {
        undoTimer?.cancel()
        undoTimer = nil
        showsCompletionUndo = false
    }

    func selectSentence(_ index: Int, lookAhead: Bool = false, autoNext: Bool = false) {
        guard isActive, let lesson = lesson, lesson.sentences.indices.contains(index) else { return }
        // 手动换句先收好跟读草稿并取消上一句；旧录音和 TTS 不会继续占用麦克风或扬声器。
        speaking.close()
        reading.stop()
        examples.reading.stop()
        // 没有时间轴时也必须停掉上一句；否则仅更新高亮却仍继续播放旧音频。
        audio.pause()
        playWhenAudioReady = false
        audioSentenceEndMs = nil
        let sentence = lesson.sentences[index]
        currentSentenceIndex = index
        highlightedSentenceIndex = index
        // 手动切句同时替换循环范围；无时间轴会清空旧范围并停留在新句供阅读。
        setLoopSentence(at: index)
        if media != nil, sentenceLoopUnavailable {
            // 起点在文件之外也算无有效时间轴：保留新句的阅读选择，不定位到旧文件末尾。
            scheduleProgress()
            return
        }
        if media != nil || isLoadingAudio, sentence.hasTiming, let start = sentence.startMs {
            // 下载和 AVPlayer 准备阶段都接受最新目标；若最终无媒体，只保存阅读位置。
            positionMs = start
            playWhenAudioReady = true
            // 原音频复用听写已使用的 AVPlayerItem 句末边界，关闭自动下一句时准确停在本句末。
            audioSentenceEndMs = audio.loopMode == .sentence || !autoNext ? sentence.endMs : nil
            audio.seek(to: start, play: true, endMs: audioSentenceEndMs)
        } else if media == nil, !isLoadingAudio, audioErrorMessage == nil, reading.configured {
            // 确认没有课文音频才使用 TTS；媒体查询失败不能当作“没有音频”。
            readSentence(index, lookAhead: lookAhead, autoNext: autoNext)
        }
        scheduleProgress()
    }

    func readAll(lookAhead: Bool) {
        guard isActive, let lesson = lesson, media == nil,
              !isLoadingAudio, audioErrorMessage == nil, reading.configured else { return }
        // 主动朗读优先于跟读设备和例句，先保存尚未上传的录音并停止其他声音。
        examples.reading.stop()
        speaking.suspend()
        playWhenAudioReady = false
        audio.pause()
        reading.read(sentences: lesson.sentences.enumerated().map { (index: $0.offset, text: $0.element.text) },
                     lookAhead: lookAhead)
    }

    func readSentence(_ index: Int, lookAhead: Bool, autoNext: Bool = false) {
        guard isActive, let lesson = lesson, lesson.sentences.indices.contains(index),
              media == nil, !isLoadingAudio, audioErrorMessage == nil, reading.configured else { return }
        // 主动朗读优先于跟读设备和例句，先保存尚未上传的录音并停止其他声音。
        examples.reading.stop()
        speaking.suspend()
        playWhenAudioReady = false
        audio.pause()
        // 保留课文的原始索引：从选中句开始连续播放，而不是把截取后的第一句错误记为第 0 句。
        let end = autoNext ? lesson.sentences.count : index + 1
        reading.read(sentences: (index..<end).map { (index: $0, text: lesson.sentences[$0].text) },
                     lookAhead: lookAhead)
    }

    /// 跟读半屏只选择练习目标，不改正文索引、高亮或滚动锚点。
    /// 先暂停原声音，随后独立的半屏播放器负责听原句；关闭后正文仍停在打开前的位置。
    func openSpeaking(_ index: Int) {
        guard isActive, let lesson = lesson, lesson.sentences.indices.contains(index) else { return }
        // 先建立半屏目标，再停止正文音频。pause/stop 会同步回调位置，
        // 此时目标已经存在，下面的位置回调就能识别“冻结正文”的状态并忽略它。
        speaking.select(SpeakingTarget(contentVersion: lesson.version, sentenceIndex: index,
                                       text: lesson.sentences[index].text))
        playWhenAudioReady = false
        audio.pause()
        reading.stop()
        examples.reading.stop()
    }

    /// 播放键也遵守自动下一句，避免仅点句时生效、底部播放键却继续播完整段。
    func togglePlayback(autoNext: Bool) {
        guard isActive, audio.isReady, let lesson = lesson else { return }
        if audio.isPlaying {
            audio.pause()
            return
        }
        let isSentenceLoop = audio.loopMode == .sentence
        // 单句循环以选中句为准，尤其停在相邻句共享的 endMs 时不能改选下一句。
        let target = !isSentenceLoop && positionMs >= audio.durationMs ? 0 : positionMs
        let index = isSentenceLoop ? currentSentenceIndex
            : (LessonTimeline.sentenceIndex(at: target, sentences: lesson.sentences) ?? currentSentenceIndex)
        let sentence = lesson.sentences.indices.contains(index) ? lesson.sentences[index] : nil
        setLoopSentence(at: index)
        guard !sentenceLoopUnavailable,
              autoNext || sentence?.hasTiming == true else { return }
        audioSentenceEndMs = isSentenceLoop || !autoNext ? sentence?.endMs : nil
        // 停在句末或间隙时，逐句播放从最近有效句的开头重播；循环范围由播放器进一步约束。
        let start = !autoNext && LessonTimeline.sentenceIndex(at: target, sentences: lesson.sentences) == nil
            ? (sentence?.startMs ?? target) : target
        playWhenAudioReady = true
        audio.seek(to: start, play: true, endMs: audioSentenceEndMs)
    }

    func seek(to milliseconds: Int, autoNext: Bool = true) {
        guard isActive, audio.isReady, let lesson = lesson else { return }
        let index = LessonTimeline.sentenceIndex(at: milliseconds, sentences: lesson.sentences)
        let sentence = index.map { lesson.sentences[$0] }
        // 拖到另一句就循环新句；拖到时间轴间隙则清空范围并暂停，不能继续套用上一句边界。
        setLoopSentence(at: index)
        let isSentenceLoop = audio.loopMode == .sentence
        audioSentenceEndMs = isSentenceLoop || !autoNext ? sentence?.endMs : nil
        let canPlay = isSentenceLoop ? sentence.flatMap { LessonAudioRange(sentence: $0)?.clamped(to: audio.durationMs) } != nil
            : (autoNext || index != nil)
        audio.seek(to: milliseconds, play: audio.isPlaying && canPlay, endMs: audioSentenceEndMs)
    }

    func updatePlaybackPosition(_ milliseconds: Int) {
        guard isActive, let lesson = lesson else { return }
        // 暂停的 AVPlayer 仍可能送来最后一次 tick；不能覆盖正在朗读的句子。
        guard !reading.isReading || audio.isPlaying else { return }
        // 半屏使用独立原句播放器；正文的暂停采样或迟到 tick 都不能改动阅读位置。
        guard speaking.target == nil else { return }
        // 只认“从终点之前到达终点”的边沿。恢复到末尾、撤销后的暂停采样都不是再次播完。
        let wasBeforeEnd = positionMs < audio.durationMs
        positionMs = min(max(0, milliseconds), LessonProgress.maximumPositionMs)
        // 时间轴是半开区间；单句恰好停在相邻句起点时，仍保留刚读完的句子，不能误跳到下一句。
        let highlightPosition = audioSentenceEndMs.map { min(positionMs, max(0, $0 - 1)) } ?? positionMs
        let index: Int?
        if audio.loopMode == .sentence, let loopIndex = audioLoopSentenceIndex,
           let range = audio.sentenceLoopRange?.clamped(to: audio.durationMs),
           (range.startMs...range.endMs).contains(positionMs) {
            // 循环末尾仍属于用户选中的句子，即使另一句覆盖了相同毫秒，也不能抢走高亮与保存索引。
            index = loopIndex
        } else {
            index = LessonTimeline.sentenceIndex(at: highlightPosition, sentences: lesson.sentences)
        }
        // 仅当高亮句、当前句或完成状态真正变化时才赋值给 @Published 属性：
        // Swift 的 @Published 在每次赋值（哪怕值相同）时都会发出 objectWillChange，
        // 加上相等性守卫后，同句内每 250ms 的播放位置推进将零次触发阅读页重绘。
        if highlightedSentenceIndex != index {
            highlightedSentenceIndex = index
        }
        // 音频间隙没有高亮，但保存最近有效句索引；不能把“不在某句内”编码成非法的 -1。
        if let index = index, currentSentenceIndex != index {
            currentSentenceIndex = index
        }
        if wasBeforeEnd, positionMs >= audio.durationMs, !completed, !isSavingCompletion,
           completionErrorMessage == nil, lesson.sentences.indices.contains(currentSentenceIndex) {
            // 同步保留自动完成意图，离页补存也能看到；确认结果走同一队列，但不弹手动撤销提示。
            completed = true
            isSavingCompletion = true
            Task { [activationGeneration] in
                await confirmCompletion(true, manual: false, version: lesson.version, generation: activationGeneration)
            }
        }
        scheduleProgress()
    }

    /// 切 Tab、返回目录或进入后台都会暂停并补存。调用同步完成暂停，网络任务在后台独立执行。
    func deactivate() {
        guard isActive else { return }
        // 先采样暂停时的精确位置，再关闭回调接收，避免退出仅保存上一次 250ms tick 的旧值。
        audio.pause()
        isActive = false
        activationGeneration = UUID()
        clearCompletionUndo()
        isSavingCompletion = false
        loadTask?.cancel()
        reading.deactivate()
        examples.deactivate()
        explanation.close()
        speaking.suspend()
        playWhenAudioReady = false
        audioGeneration = UUID()
        audioTask?.cancel()
        audioTask = nil
        isLoadingAudio = false
        hasResolvedMedia = false
        audio.reset()
        scheduleProgress()
        Task { [saver] in await saver.flush() }
    }

    /// 场景暂时失活只暂停和保存；不销毁文件，也不在重新前台时自动播放。
    func suspend(preservingPermissionRequest: Bool = false) {
        // 离屏页面也可能收到场景通知；此时不能操作当前入口共用的跟读模型或保存旧进度。
        guard isActive else { return }
        // 麦克风系统弹窗本身也会使场景 inactive；只在该瞬间保留权限请求。
        // 真正进入 background 或离页时仍无条件失效，防止用户回来后意外自动录音。
        if !preservingPermissionRequest || !speaking.isRequestingPermission { speaking.suspend() }
        reading.stop()
        examples.reading.stop()
        playWhenAudioReady = false
        audio.pause()
        scheduleProgress()
        Task { [saver] in await saver.flush() }
    }

    private func startAudioLoading() {
        guard !isLoadingAudio, !audio.isReady else { return }
        audioGeneration = UUID()
        let generation = audioGeneration
        isLoadingAudio = true
        hasResolvedMedia = false
        audioErrorMessage = nil
        audioTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                if self.audioGeneration == generation {
                    self.isLoadingAudio = false
                    self.audioTask = nil
                }
            }
            do {
                // 统一走 O1/O2 缓存优先 + 流式边下边播 + 断网回落解析入口：
                // 命中本机缓存零 `/content` 流量并持 `.borrowedCached` + pin；未命中则流式首包即播并在收完后写穿 O1。
                let resolution = try await self.service.resolveLessonAudioSource(
                    lessonId: self.lessonId,
                    lessonTitle: self.lesson?.title,
                    contentVersion: self.lesson?.version,
                    metadataProvider: { [weak self] in
                        (self?.lesson?.title, self?.lesson?.version)
                    }
                )
                try Task.checkCancellation()
                guard self.audioGeneration == generation, self.isActive else {
                    if case .ready(_, let source, _) = resolution {
                        // 页面已退出或开启了新一轮加载：按所有权安全归还（绝不删缓存文件，立即释放 pin 或取消流）。
                        source.releaseByOwnership()
                    }
                    return
                }
                switch resolution {
                case .none:
                    self.media = nil
                    // 仅在服务端明确返回 204 / null 时标记已解析为无音频，允许按需查询 TTS 能力。
                    self.hasResolvedMedia = true
                    return
                case .ready(let media, let source, let isOfflineFallback):
                    self.media = media
                    self.hasResolvedMedia = true
                    // 上一次失败会 reset 清空循环范围。每次安装媒体都从最新选中句重建，
                    // 既支持失败重试，也能接住下载期间的切句，避免显示单句模式却没有可循环区间。
                    self.setLoopSentence(at: self.currentSentenceIndex)
                    do {
                        try await self.audio.prepare(
                            source: source,
                            positionMs: self.positionMs,
                            playWhenReady: self.playWhenAudioReady,
                            endMs: self.audioSentenceEndMs
                        )
                        if case .streaming(let handle) = source {
                            // 若全部字节已落盘（例如短音频或本地高速网络），等本地 O1 写穿收尾以立刻确立所有权与 pin；
                            // 大文件慢速边下边播时零阻塞立刻返回。
                            await handle.waitForCacheCommitIfFullyDownloaded()
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // 坏音频缓存自愈闭环：若本机 `.borrowedCached` 音频无法被 AVFoundation 解码，
                        // 先释放播放器并删除损坏缓存条目；联网状态下自动跳过缓存流式重下一次覆盖修复。
                        guard source.isBorrowedCachedFile else {
                            throw error
                        }
                        self.audio.reset()
                        await self.service.invalidateCachedLessonAudio(lessonId: self.lessonId, mediaId: media.id)
                        guard !isOfflineFallback else {
                            throw error
                        }
                        try Task.checkCancellation()
                        guard self.audioGeneration == generation, self.isActive else { return }
                        let healedSource = try await self.service.prepareLessonAudioSource(
                            for: media,
                            lessonId: self.lessonId,
                            lessonTitle: self.lesson?.title,
                            contentVersion: self.lesson?.version,
                            bypassCache: true,
                            metadataProvider: { [weak self] in
                                (self?.lesson?.title, self?.lesson?.version)
                            }
                        )
                        guard !Task.isCancelled, self.audioGeneration == generation, self.isActive else {
                            healedSource.releaseByOwnership()
                            return
                        }
                        self.setLoopSentence(at: self.currentSentenceIndex)
                        try await self.audio.prepare(
                            source: healedSource,
                            positionMs: self.positionMs,
                            playWhenReady: self.playWhenAudioReady,
                            endMs: self.audioSentenceEndMs
                        )
                        if case .streaming(let handle) = healedSource {
                            await handle.waitForCacheCommitIfFullyDownloaded()
                        }
                    }
                    try Task.checkCancellation()
                }
            } catch is CancellationError {
                if self.audioGeneration == generation { self.audio.reset() }
            } catch {
                guard self.audioGeneration == generation, self.isActive else { return }
                // 查询或加载失败绝不能当作“无原音频”而偷偷回退到 TTS。
                self.hasResolvedMedia = false
                self.audio.reset()
                self.audioErrorMessage = "音频加载失败，请重试。"
            }
        }
    }

    private func scheduleProgress() {
        guard let lesson = lesson, lesson.sentences.indices.contains(currentSentenceIndex) else { return }
        saver.schedule(LessonProgress(
            contentVersion: lesson.version, sentenceIndex: currentSentenceIndex,
            positionMs: positionMs, completed: completed
        ))
    }

    deinit {
        audioTask?.cancel()
    }
}

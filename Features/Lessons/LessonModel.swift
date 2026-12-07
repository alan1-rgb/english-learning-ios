import Foundation
import Combine

/// 阅读进度与音频状态分开：没有音频也能选择句子、恢复阅读位置并保存。
@MainActor
final class LessonModel: ObservableObject {
    @Published private(set) var lesson: LessonDetail?
    @Published private(set) var media: LessonMedia?
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingAudio = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var audioErrorMessage: String?
    @Published private(set) var currentSentenceIndex = 0
    @Published private(set) var highlightedSentenceIndex: Int?
    @Published private(set) var positionMs = 0
    @Published private(set) var completed = false
    @Published private(set) var isActive = false

    let audio = LessonAudioPlayer()
    let reading: TTSReadingModel
    let speaking: LessonSpeakingModel
    // 例句使用独立朗读模型，不走课文的 onSentenceChange，避免把例句序号写成阅读进度。
    let examples: ExamplesModel
    let lessonId: String
    private let service: LessonsService
    private let saver: LessonProgressSaver
    // 页面退出后即使下载已经返回，也不能安装播放器或触发自动定位。
    private var audioTask: Task<Void, Never>?
    private var audioGeneration = UUID()
    private var playWhenAudioReady = false
    private var readingObservation: AnyCancellable?
    private var speakingObservation: AnyCancellable?

    init(lessonId: String, service: LessonsService, reading: TTSReadingModel? = nil) {
        self.lessonId = lessonId
        self.service = service
        self.reading = reading ?? TTSReadingModel(service: service.ttsService)
        speaking = service.speakingModel(lessonId: lessonId)
        examples = ExamplesModel(service: service.examplesService)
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
        speaking.onWillUseAudio = { [weak self] in
            self?.playWhenAudioReady = false
            self?.reading.stop()
            self?.examples.reading.stop()
            self?.audio.pause()
        }
        self.reading.onSentenceChange = { [weak self] index in
            guard let self = self, self.isActive, !self.audio.isPlaying else { return }
            self.highlightedSentenceIndex = index
            if let index = index {
                self.currentSentenceIndex = index
                self.scheduleProgress()
            }
        }
    }

    func activate() async {
        isActive = true
        if lesson == nil { await load() }
        if lesson != nil, isActive {
            startAudioLoading()
            // 等待的是异步网络任务，不会阻塞主线程；调用方可以确定本轮媒体查询已结束。
            if let audioTask = audioTask { await audioTask.value }
        }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // 返回目录后立刻重进，先等上一次退出保存，再读取服务器的恢复位置。
            await saver.flush()
            try Task.checkCancellation()
            let lesson = try await service.lesson(id: lessonId)
            try Task.checkCancellation()
            guard isActive else { return }
            // 刷新正文时丢弃旧版本的例句目标和请求，不让历史句子结果附到新正文上。
            examples.close()
            self.lesson = lesson
            saver.prepare(contentVersion: lesson.version)
            let progress = lesson.restoredProgress
            currentSentenceIndex = progress.sentenceIndex
            positionMs = progress.positionMs
            completed = progress.completed
            highlightedSentenceIndex = lesson.sentences.isEmpty ? nil : currentSentenceIndex
        } catch is CancellationError {
            // 离开页面不弹错误；保留为空，下次进入重新获取。
        } catch {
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

    func selectSentence(_ index: Int, lookAhead: Bool = false) {
        guard isActive, let lesson = lesson, lesson.sentences.indices.contains(index) else { return }
        // 手动换句先收好跟读草稿并取消上一句；旧录音和 TTS 不会继续占用麦克风或扬声器。
        speaking.close()
        reading.stop()
        examples.reading.stop()
        let sentence = lesson.sentences[index]
        currentSentenceIndex = index
        highlightedSentenceIndex = index
        if media != nil || isLoadingAudio, sentence.hasTiming, let start = sentence.startMs {
            // 下载和 AVPlayer 准备阶段都接受最新目标；若最终无媒体，只保存阅读位置。
            positionMs = start
            playWhenAudioReady = true
            audio.seek(to: start, play: true)
        } else if media == nil, !isLoadingAudio, audioErrorMessage == nil, reading.configured {
            // 确认没有课文音频才使用 TTS；媒体查询失败不能当作“没有音频”。
            readSentence(index, lookAhead: lookAhead)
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

    func readSentence(_ index: Int, lookAhead: Bool) {
        guard isActive, let lesson = lesson, lesson.sentences.indices.contains(index),
              media == nil, !isLoadingAudio, audioErrorMessage == nil, reading.configured else { return }
        // 主动朗读优先于跟读设备和例句，先保存尚未上传的录音并停止其他声音。
        examples.reading.stop()
        speaking.suspend()
        playWhenAudioReady = false
        audio.pause()
        reading.read(sentences: [(index: index, text: lesson.sentences[index].text)], lookAhead: lookAhead)
    }

    /// 打开跟读面板只选择句子并保存阅读位置，不触发此句的原音频或 TTS。
    func openSpeaking(_ index: Int) {
        guard isActive, let lesson = lesson, lesson.sentences.indices.contains(index) else { return }
        playWhenAudioReady = false
        reading.stop()
        examples.reading.stop()
        audio.pause()
        currentSentenceIndex = index
        highlightedSentenceIndex = index
        speaking.select(SpeakingTarget(contentVersion: lesson.version, sentenceIndex: index,
                                       text: lesson.sentences[index].text))
        scheduleProgress()
    }

    func seek(to milliseconds: Int) {
        guard isActive, audio.isReady else { return }
        audio.seek(to: milliseconds, play: audio.isPlaying)
    }

    func updatePlaybackPosition(_ milliseconds: Int) {
        guard isActive, let lesson = lesson else { return }
        // 暂停的 AVPlayer 仍可能送来最后一次 tick；不能覆盖正在朗读的句子。
        guard !reading.isReading || audio.isPlaying else { return }
        // 原音频暂停时送来的最后一次位置不能把跟读目标挪回之前播放的句子。
        guard speaking.target == nil || audio.isPlaying else { return }
        positionMs = min(max(0, milliseconds), LessonProgress.maximumPositionMs)
        let index = LessonTimeline.sentenceIndex(at: positionMs, sentences: lesson.sentences)
        highlightedSentenceIndex = index
        // 音频间隙没有高亮，但保存最近有效句索引；不能把“不在某句内”编码成非法的 -1。
        if let index = index { currentSentenceIndex = index }
        if audio.durationMs > 0, positionMs >= audio.durationMs { completed = true }
        scheduleProgress()
    }

    /// 切 Tab、返回目录或进入后台都会暂停并补存。调用同步完成暂停，网络任务在后台独立执行。
    func deactivate() {
        guard isActive else { return }
        // 先采样暂停时的精确位置，再关闭回调接收，避免退出仅保存上一次 250ms tick 的旧值。
        audio.pause()
        isActive = false
        reading.deactivate()
        examples.deactivate()
        speaking.suspend()
        playWhenAudioReady = false
        audioGeneration = UUID()
        audioTask?.cancel()
        audioTask = nil
        isLoadingAudio = false
        audio.reset()
        scheduleProgress()
        Task { [saver] in await saver.flush() }
    }

    /// 场景暂时失活只暂停和保存；不销毁文件，也不在重新前台时自动播放。
    func suspend(preservingPermissionRequest: Bool = false) {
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
                let media = try await self.service.media(lessonId: self.lessonId)
                try Task.checkCancellation()
                guard self.audioGeneration == generation, self.isActive else { return }
                guard let media = media else {
                    self.media = nil
                    return
                }
                guard media.lessonId == self.lessonId else { throw APIError.invalidResponse }
                self.media = media
                let fileURL = try await self.service.downloadMedia(id: media.id)
                // 下载任务与页面生命周期可能交错；不交给播放器的文件也必须删除。
                guard !Task.isCancelled, self.audioGeneration == generation, self.isActive else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                try await self.audio.prepare(
                    fileURL: fileURL, positionMs: self.positionMs, playWhenReady: self.playWhenAudioReady
                )
                try Task.checkCancellation()
            } catch is CancellationError {
                if self.audioGeneration == generation { self.audio.reset() }
            } catch {
                guard self.audioGeneration == generation, self.isActive else { return }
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

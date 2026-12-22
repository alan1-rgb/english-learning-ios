import AVFoundation
import Combine
import Foundation

/// 区分课文音频文件的三种所有权，避免 `reset()` / `deinit` 误删共享缓存或遗漏临时文件清理。
enum LessonAudioSource {
    /// 播放器独占的临时文件（兼容既有 `prepare(fileURL:)` 与测试）：`reset()` / `deinit` 时由播放器删除。
    case temporaryFile(URL)
    /// 账号缓存层拥有的只读本地文件：播放器只读，`reset()` / `deinit` 绝不删除。
    case cachedFile(URL)
    /// 流式边下边播会话：`reset()` / `deinit` 时取消未完成请求并清理未提交缓存的 `.part` 文件；
    /// 若已完整下载并原子提交给缓存层，则文件所有权归缓存层，播放器绝不删除。
    case streaming(LessonStreamingAudioHandle)
}

/// AVPlayer 只负责播放与时间观察；课程接口和进度接口由 LessonModel 管理。
/// 支持本地临时文件、账号隔离只读缓存与流式边下边播三种音源，并按所有权严格控制清理范围。
@MainActor
final class LessonAudioPlayer: ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs = 0
    @Published private(set) var durationMs = 0
    @Published private(set) var errorMessage: String?
    // 倍速和三态循环是当前播放器实例的偏好；暂停、定位与重试文件时继续保留。
    // 听写使用独立实例，默认不循环；句子范围仅由课文模型显式提供。
    @Published private(set) var rate: Float = 1
    @Published private(set) var loopMode: LessonLoopMode = .off
    private(set) var sentenceLoopRange: LessonAudioRange?
    /// 记录就绪阶段跳过 0ms 零容差初始 seek 的次数（供单测验证优化生效，不影响业务状态）。
    private(set) var initialZeroSeekSkippedCount = 0
    static let supportedRates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    var onPositionChange: ((Int) -> Void)?
    // 开播意图优先通知页面取消 TTS，保证两条声音通道不会同时发声。
    var onWillPlay: (() -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var durationObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var currentSource: LessonAudioSource?
    private var seekGeneration = UUID()
    private var isSeeking = false
    private var playAfterSeek = false
    // isPlaying 只描述眼前是否在播放；定位尚未完成时，也可能已经收到了用户的开播请求。
    // 切循环模式应保留这份意图，不能把等待定位误认为用户主动暂停。
    var wantsPlayback: Bool { playAfterSeek }
    private var preparationGeneration = UUID()
    private var requestedPositionMs = 0
    // 听写只播放一句。把结束点交给 AVPlayerItem，避免等待 250ms 进度回调时多播下一句。
    // nil 代表原有的整段播放；普通课文调用无需传入这个可选参数。
    private var playbackEndMs: Int?
    private var ownsAudioSession = false
    /// 音频会话协调器：负责取消旧的延迟停用并把 `setActive(false)` 移到后台串行队列防抖执行。
    private let audioSession: AudioSessionCoordinator

    init(audioSession: AudioSessionCoordinator = .shared) {
        self.audioSession = audioSession
        // 每四分之一秒更新一次高亮即可；保存另有节流，不会每个播放 tick 都请求服务器。
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isReady, !self.isSeeking,
                      self.isPlaying || self.player.timeControlStatus != .paused else { return }
                // 暂停已同步采样当前位置，停止后迟到的 tick 不应覆盖手动选择的阅读句子。
                // Task 可能排在一次 seek 完成之后执行，现场采样才能避开旧 tick 携带的过期时间。
                self.updatePosition(self.player.currentTime())
                self.isPlaying = self.player.timeControlStatus != .paused
            }
        }
    }

    /// 兼容既有本地临时文件入口：内部按 `.temporaryFile` 所有权转发到统一 `prepare(source:...)`。
    func prepare(fileURL: URL, positionMs: Int, playWhenReady: Bool = false, endMs: Int? = nil) async throws {
        try await prepare(
            source: .temporaryFile(fileURL),
            positionMs: positionMs,
            playWhenReady: playWhenReady,
            endMs: endMs
        )
    }

    /// 统一准备任意音源（临时文件、账号缓存或流式边下边播）：
    /// 并行加载 `.duration` 与 `.isPlayable`，并在 0ms 初始就绪时跳过冗余零容差 seek。
    func prepare(source: LessonAudioSource, positionMs: Int, playWhenReady: Bool = false, endMs: Int? = nil) async throws {
        // prepare 内部会 reset 清理旧媒体，但下载期间刚选择的循环句必须交给新文件。
        let pendingRange = sentenceLoopRange
        reset()
        sentenceLoopRange = pendingRange
        // 下载期间用户可能已经点选单句；安装新媒体时恢复这次播放的句末，避免 reset 丢掉边界。
        playbackEndMs = endMs
        let generation = preparationGeneration
        requestedPositionMs = min(max(0, positionMs), LessonProgress.maximumPositionMs)
        playAfterSeek = playWhenReady
        currentSource = source

        let asset: AVURLAsset
        switch source {
        case .temporaryFile(let url), .cachedFile(let url):
            asset = AVURLAsset(url: url)
        case .streaming(let handle):
            // 尽早启动顺序流下载，使首包下载与 AVURLAsset 元数据探测重叠执行。
            handle.start()
            asset = handle.asset
        }

        // 并行加载时长与可播性，消除旧版两次串行 await 带来的额外就绪延迟。
        let (duration, playable) = try await asset.load(.duration, .isPlayable)
        try Task.checkCancellation()
        guard preparationGeneration == generation else { throw CancellationError() }
        guard playable, duration.seconds.isFinite, duration.seconds > 0,
              duration.seconds < Double(Int.max / 1_000) else {
            throw APIError.invalidRequest("音频暂时无法播放。")
        }
        durationMs = Int(duration.seconds * 1_000)
        let item = AVPlayerItem(asset: asset)

        // 观察流式 VBR 音频在缓冲过程中的时长精修，同步更新总时长与句末边界。
        durationObserver = item.observe(\.duration, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.player.currentItem === item else { return }
                let seconds = item.duration.seconds
                guard seconds.isFinite, seconds > 0, seconds < Double(Int.max / 1_000) else { return }
                let updatedDurationMs = Int(seconds * 1_000)
                guard updatedDurationMs != self.durationMs else { return }
                self.durationMs = updatedDurationMs
                self.installForwardPlaybackEndTime(for: item, anchorMs: self.positionMs)
            }
        }

        // 状态可能在后台更新，统一切回 MainActor。校验 item 身份，忽略重试前的迟到回调。
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    // 就绪前的点句或正文并行加载都可能已更新目标；统一按最新 requestedPositionMs 处理。
                    self.handleReadyToPlay(item: item)
                case .failed:
                    self.fail()
                default:
                    break
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.player.currentItem === item else { return }
                // 定位期间的旧结束通知直接忽略；暂停/后台会清除播放意图，不得再次开播。
                guard !self.isSeeking, self.playAfterSeek else { return }
                let time = self.player.currentTime()
                guard time.seconds.isFinite, time.seconds >= 0,
                      time.seconds < Double(Int.max / 1_000) else { return }
                // 系统时间使用分数表示，四舍五入到毫秒避免 99.999ms 被截成 99ms 而漏掉句末。
                let endedAt = Int((time.seconds * 1_000).rounded())
                let target = self.loopMode.repeatTarget(
                    at: endedAt, durationMs: self.durationMs,
                    sentenceRange: self.sentenceLoopRange, playbackEndMs: self.playbackEndMs
                )
                // 模式切换或切句后，迟到通知可能属于上一段；未到新终点时不暂停新播放。
                let end = self.effectiveEndMs ?? self.durationMs
                guard endedAt >= end else { return }
                self.updatePosition(time)
                if let target = target {
                    // 自动循环保留音频会话，也沿用句末边界，防止第一轮后漏播到下一句。
                    self.seek(to: target, play: true, endMs: self.playbackEndMs)
                } else {
                    self.pause()
                }
            }
        }
        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.player.currentItem === item else { return }
                self.fail()
            }
        }
        player.replaceCurrentItem(with: item)
    }

    /// 当课文正文与音频并行加载、正文晚于音频初始化返回时，同步恢复出的播放位置与句末边界：
    /// - 播放器尚未就绪：仅更新待定位目标与句末边界，待 readyToPlay 一次性落位，避免多余 seek；
    /// - 播放器已先就绪：立刻安装句末边界；若目标位置 > 0（或单句循环句首 > 0），补做一次零容差精确 seek。
    func applyRestoredPlaybackTarget(positionMs: Int, endMs: Int?) {
        let clamped = min(max(0, positionMs), LessonProgress.maximumPositionMs)
        playbackEndMs = endMs
        requestedPositionMs = clamped
        guard isReady else { return }
        let target = clampedTargetPosition(for: clamped)
        if let item = player.currentItem {
            installForwardPlaybackEndTime(for: item, anchorMs: target)
        }
        if target > 0 && abs(self.positionMs - target) > 1 {
            seek(to: clamped, play: playAfterSeek, endMs: endMs)
        }
    }

    func setRate(_ value: Float) {
        guard Self.supportedRates.contains(value) else { return }
        rate = value
        // 定位完成前不直接改 AVPlayer.rate，否则设为非零会提前开始播放。
        // 暂停时只记住选择，下次 play() 再用它，不能因选择倍速意外开播。
        if isPlaying, !isSeeking { player.rate = value }
    }

    func cycleLoopMode() { loopMode = loopMode.next }

    /// 直接设置循环模式（用于进入课文时按账号「单句循环」偏好初始化，或在设置页同步切换）。
    func setLoopMode(_ mode: LessonLoopMode) { loopMode = mode }

    /// 选句与循环偏好分开保存；无时间轴传 nil，清除旧句，不能继续循环之前的内容。
    /// 调用方随后 seek 安装新边界；暂停状态下设置范围本身不会发声。
    func setLoopSentence(_ sentence: LessonSentence?) {
        sentenceLoopRange = sentence.flatMap { LessonAudioRange(sentence: $0) }
    }

    private var effectiveEndMs: Int? {
        if loopMode == .sentence { return sentenceLoopRange?.clamped(to: durationMs)?.endMs }
        return playbackEndMs.map { min(max(0, $0), durationMs) }
    }

    private func clampedTargetPosition(for milliseconds: Int) -> Int {
        var target = min(milliseconds, durationMs)
        let range = sentenceLoopRange?.clamped(to: durationMs)
        if loopMode == .sentence, let range = range,
           target < range.startMs || target >= range.endMs {
            // 在句末恢复播放时回到本句开头；单句循环不能从相邻句的起点开始播放。
            target = range.startMs
        }
        return target
    }

    private func installForwardPlaybackEndTime(for item: AVPlayerItem, anchorMs: Int) {
        // 使用媒体自身的终点停止解码，不依赖 250ms 的 UI tick，倍速下也不多播下一句。
        item.forwardPlaybackEndTime = effectiveEndMs.map {
            CMTime(value: Int64(max(anchorMs, $0)), timescale: 1_000)
        } ?? .invalid
    }

    /// 处理 `AVPlayerItem.status == .readyToPlay`：
    /// 新开课文（目标位置 0ms 且当前已在 50ms 以内）跳过高开销的零容差 `seek(to: 0)`，直接就绪；
    /// 恢复历史进度、点句或非零句首循环仍走零容差精确 seek，确保句界与听写不串音。
    private func handleReadyToPlay(item: AVPlayerItem) {
        let target = clampedTargetPosition(for: requestedPositionMs)
        let currentSeconds = player.currentTime().seconds
        let currentMs = (currentSeconds.isFinite && currentSeconds >= 0) ? Int(currentSeconds * 1_000) : Int.max
        if target == 0 && currentMs < 50 {
            initialZeroSeekSkippedCount += 1
            installForwardPlaybackEndTime(for: item, anchorMs: 0)
            isSeeking = false
            isReady = true
            updatePosition(player.currentTime())
            isPlaying = false
            if playAfterSeek { play() }
        } else {
            seek(to: requestedPositionMs, play: playAfterSeek, preparing: true)
        }
    }

    func togglePlayback() {
        guard isReady, !isSeeking else { return }
        if isPlaying {
            pause()
        } else if positionMs >= durationMs {
            seek(to: 0, play: true)
        } else {
            play()
        }
    }

    func pause() {
        // 允许定位完成，但清除自动播放意图；系统暂时失活时不会丢失尚未恢复的位置。
        // 已经暂停后，用户可能手动选了无时间轴的句子；再次 pause 不能用旧音频位置覆盖它。
        let shouldSample = playAfterSeek || isPlaying || player.timeControlStatus != .paused
        if isPlaying {
            CrashLogStore.shared.recordBreadcrumb("lesson:audio.pause")
        }
        playAfterSeek = false
        player.pause()
        if shouldSample, isReady, !isSeeking { updatePosition(player.currentTime()) }
        isPlaying = false
        releaseAudioSession()
    }

    func seek(to milliseconds: Int, play: Bool, preparing: Bool = false, endMs: Int? = nil) {
        // 准备阶段沿用用户最新选句的终点；普通 seek 则恢复整段播放，不能遗留听写边界。
        if !preparing { playbackEndMs = endMs }
        if play { onWillPlay?() }
        requestedPositionMs = min(max(0, milliseconds), LessonProgress.maximumPositionMs)
        playAfterSeek = play
        guard isReady || preparing || isSeeking else { return }
        let target = clampedTargetPosition(for: requestedPositionMs)
        if let item = player.currentItem {
            installForwardPlaybackEndTime(for: item, anchorMs: target)
        }
        seekGeneration = UUID()
        let generation = seekGeneration
        isSeeking = true
        playAfterSeek = play
        player.pause()
        player.seek(to: CMTime(value: Int64(target), timescale: 1_000),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self = self, self.seekGeneration == generation else { return }
                self.isSeeking = false
                guard finished else {
                    if preparing { self.fail() }
                    return
                }
                self.isReady = true
                self.updatePosition(self.player.currentTime())
                self.isPlaying = false
                if self.playAfterSeek { self.play() }
            }
        }
    }

    func reset() {
        preparationGeneration = UUID()
        seekGeneration = UUID()
        player.currentItem?.cancelPendingSeeks()
        isSeeking = false
        pause()
        statusObserver?.invalidate()
        statusObserver = nil
        durationObserver?.invalidate()
        durationObserver = nil
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = failureObserver { NotificationCenter.default.removeObserver(observer) }
        endObserver = nil
        failureObserver = nil
        player.replaceCurrentItem(with: nil)
        // 按音源所有权分类清理：只删播放器独占临时文件或取消未完成流式 staging，绝不删缓存文件。
        Self.releaseSource(currentSource)
        currentSource = nil
        isReady = false
        errorMessage = nil
        playbackEndMs = nil
        sentenceLoopRange = nil
        positionMs = 0
        durationMs = 0
    }

    private func play() {
        // 无可靠时间轴时单句模式降级为暂停，不能暗中按整篇播放，更不能反复定位到 0。
        guard loopMode != .sentence || sentenceLoopRange?.clamped(to: durationMs) != nil else {
            playAfterSeek = false
            isPlaying = false
            return
        }
        onWillPlay?()
        do {
            // 使用系统播放会话，即使静音开关开启也能听课；经由协调器激活，取消任何待执行的延迟停用。
            try audioSession.activate(category: .playback, mode: .spokenAudio)
            ownsAudioSession = true
            // 每次恢复或定位后都显式使用选择的倍速；普通 play() 会恢复成 1 倍速。
            player.playImmediately(atRate: rate)
            // 结束时系统可能先把 rate 降为 0，再发结束通知；用播放意图判断循环，
            // 避免周期 tick 提前把 isPlaying 改成 false 后漏掉一次循环。pause() 会清除此意图。
            playAfterSeek = true
            isPlaying = true
            CrashLogStore.shared.recordBreadcrumb("lesson:audio.play")
        } catch {
            fail()
        }
    }

    private func releaseAudioSession() {
        guard ownsAudioSession else { return }
        // 仅通知协调器在后台队列延迟停用会话：既不阻塞主线程，也能在立刻切入听写播放时被自动合并取消。
        audioSession.scheduleDeactivate()
        ownsAudioSession = false
    }

    private func updatePosition(_ time: CMTime) {
        guard time.seconds.isFinite, time.seconds >= 0,
              time.seconds < Double(Int.max / 1_000) else { return }
        positionMs = min(Int(time.seconds * 1_000), durationMs)
        onPositionChange?(positionMs)
    }

    private func fail() {
        pause()
        isReady = false
        errorMessage = "音频加载失败，请重试。"
    }

    /// 统一释放音频源：区分独占临时文件、共享只读缓存与流式句柄，避免 `reset()` / `deinit` 行为不一致。
    nonisolated private static func releaseSource(_ source: LessonAudioSource?) {
        guard let source = source else { return }
        switch source {
        case .temporaryFile(let fileURL):
            // 临时音频文件删除属于磁盘 I/O，移到后台低优先级队列执行，避免在页面转场帧阻塞主线程。
            DispatchQueue.global(qos: .utility).async {
                try? FileManager.default.removeItem(at: fileURL)
            }
        case .cachedFile:
            // 缓存层拥有的共享音频文件：播放器只读，绝不删除。
            break
        case .streaming(let handle):
            // 取消未完成网络任务并清理未提交缓存的 `.part` 文件；已落盘缓存由缓存层保留。
            handle.cancel()
        }
    }

    deinit {
        // 回调闭包只弱引用播放器；移除观察者并暂停，避免页面释放后继续发声或持有文件。
        player.pause()
        if ownsAudioSession {
            audioSession.scheduleDeactivate()
        }
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        statusObserver?.invalidate()
        durationObserver?.invalidate()
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = failureObserver { NotificationCenter.default.removeObserver(observer) }
        Self.releaseSource(currentSource)
    }
}

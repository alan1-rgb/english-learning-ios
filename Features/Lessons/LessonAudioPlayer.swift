import AVFoundation
import Combine
import Foundation

/// AVPlayer 只负责播放与时间观察；课程接口和进度接口由 LessonModel 管理。
/// 音频下载到临时文件后才启用控件，文件随播放器释放，不能当作离线缓存长期保留。
@MainActor
final class LessonAudioPlayer: ObservableObject {
    @Published private(set) var isReady = false
    @Published private(set) var isPlaying = false
    @Published private(set) var positionMs = 0
    @Published private(set) var durationMs = 0
    @Published private(set) var errorMessage: String?
    // 倍速和整篇循环是当前播放器实例的偏好；暂停、定位与重试文件时继续保留。
    // 默认值仍是原来的正常速度、播放一次，因此听写复用此类时不会自动循环。
    @Published private(set) var rate: Float = 1
    @Published private(set) var isLooping = false
    static let supportedRates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    var onPositionChange: ((Int) -> Void)?
    // 开播意图优先通知页面取消 TTS，保证两条声音通道不会同时发声。
    var onWillPlay: (() -> Void)?

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var fileURL: URL?
    private var seekGeneration = UUID()
    private var isSeeking = false
    private var playAfterSeek = false
    private var preparationGeneration = UUID()
    private var requestedPositionMs = 0
    // 听写只播放一句。把结束点交给 AVPlayerItem，避免等待 250ms 进度回调时多播下一句。
    // nil 代表原有的整段播放；普通课文调用无需传入这个可选参数。
    private var playbackEndMs: Int?
    private var ownsAudioSession = false

    init() {
        // 每四分之一秒更新一次高亮即可；保存另有节流，不会每个播放 tick 都请求服务器。
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4), queue: .main
        ) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self = self, self.isReady, !self.isSeeking,
                      self.isPlaying || self.player.timeControlStatus != .paused else { return }
                // 暂停已同步采样当前位置，停止后迟到的 tick 不应覆盖手动选择的阅读句子。
                self.updatePosition(time)
                self.isPlaying = self.player.timeControlStatus != .paused
            }
        }
    }

    func prepare(fileURL: URL, positionMs: Int, playWhenReady: Bool = false, endMs: Int? = nil) async throws {
        reset()
        // 下载期间用户可能已经点选单句；安装新媒体时恢复这次播放的句末，避免 reset 丢掉边界。
        playbackEndMs = endMs
        let generation = preparationGeneration
        requestedPositionMs = positionMs
        playAfterSeek = playWhenReady
        self.fileURL = fileURL
        let asset = AVURLAsset(url: fileURL)
        let duration = try await asset.load(.duration)
        let playable = try await asset.load(.isPlayable)
        try Task.checkCancellation()
        guard preparationGeneration == generation else { throw CancellationError() }
        guard playable, duration.seconds.isFinite, duration.seconds > 0,
              duration.seconds < Double(Int.max / 1_000) else {
            throw APIError.invalidRequest("音频暂时无法播放。")
        }
        durationMs = Int(duration.seconds * 1_000)
        let item = AVPlayerItem(asset: asset)
        // 状态可能在后台更新，统一切回 MainActor。校验 item 身份，忽略重试前的迟到回调。
        statusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    // 就绪前的点句可以更新目标；不能使用 prepare 调用时捕获的旧位置。
                    self.seek(to: self.requestedPositionMs, play: self.playAfterSeek, preparing: true)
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
                // 先记住结束前是否仍有播放意图，再保存结尾位置；后台暂停后的迟到通知不能重播。
                // 听写设置过单句终点时始终停止，不让整篇循环越过听写题目的边界。
                let shouldRepeat = self.isLooping && self.playbackEndMs == nil
                    && self.playAfterSeek && !self.isSeeking
                if shouldRepeat {
                    // 自动循环保留音频会话，避免每轮都通知其他音乐 App 恢复再立刻打断。
                    self.updatePosition(self.player.currentTime())
                    self.seek(to: 0, play: true)
                } else {
                    self.pause()
                    self.updatePosition(self.player.currentTime())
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

    func setRate(_ value: Float) {
        guard Self.supportedRates.contains(value) else { return }
        rate = value
        // 定位完成前不直接改 AVPlayer.rate，否则设为非零会提前开始播放。
        // 暂停时只记住选择，下次 play() 再用它，不能因选择倍速意外开播。
        if isPlaying, !isSeeking { player.rate = value }
    }

    func toggleLooping() { isLooping.toggle() }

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
        playAfterSeek = false
        player.pause()
        if isReady, !isSeeking { updatePosition(player.currentTime()) }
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
        let target = min(requestedPositionMs, durationMs)
        // AVFoundation 在这个时间停止解码播放；字幕终点超出文件长度时以文件结尾为准。
        player.currentItem?.forwardPlaybackEndTime = playbackEndMs.map {
            CMTime(value: Int64(min(max(target, $0), durationMs)), timescale: 1_000)
        } ?? .invalid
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
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = failureObserver { NotificationCenter.default.removeObserver(observer) }
        endObserver = nil
        failureObserver = nil
        player.replaceCurrentItem(with: nil)
        if let fileURL = fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        isReady = false
        errorMessage = nil
        playbackEndMs = nil
        positionMs = 0
        durationMs = 0
    }

    private func play() {
        onWillPlay?()
        do {
            // 使用系统播放会话，即使静音开关开启也能听课；本阶段不声明后台播放能力。
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            ownsAudioSession = true
            // 每次恢复或定位后都显式使用选择的倍速；普通 play() 会恢复成 1 倍速。
            player.playImmediately(atRate: rate)
            // 结束时系统可能先把 rate 降为 0，再发结束通知；用播放意图判断循环，
            // 避免周期 tick 提前把 isPlaying 改成 false 后漏掉一次循环。pause() 会清除此意图。
            playAfterSeek = true
            isPlaying = true
        } catch {
            fail()
        }
    }

    private func releaseAudioSession() {
        guard ownsAudioSession else { return }
        // 仅释放本播放器激活的会话，让此前被中断的音乐 App 有机会恢复。
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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

    deinit {
        // 回调闭包只弱引用播放器；移除观察者并暂停，避免页面释放后继续发声或持有文件。
        player.pause()
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        if let observer = timeObserver { player.removeTimeObserver(observer) }
        statusObserver?.invalidate()
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = failureObserver { NotificationCenter.default.removeObserver(observer) }
        if let fileURL = fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }
}

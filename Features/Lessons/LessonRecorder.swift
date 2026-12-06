import AVFoundation
import Foundation

/// 模型只依赖这个协议，负责界面状态、最长 120 秒的限制、进入后台时停止，以及删除旧录音。
/// elapsed 的单位是秒；meter 是 0...1 的相对音量，不是分贝，也不是语音评分。
/// 回调始终在 MainActor 上执行，模型可以直接更新供 SwiftUI 使用的状态。
@MainActor
protocol LessonRecordingDevice: AnyObject {
    var onUpdate: ((TimeInterval, Float) -> Void)? { get set }
    var onPlaybackFinished: (() -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }
    /// 直接读取设备当前时长，用于松手时判断 1 秒边界；可选值兼容没有计时硬件的测试替身。
    var currentDuration: TimeInterval? { get }
    func requestPermission() async -> Bool
    func start() throws -> URL
    func stop() throws
    func play(url: URL) throws
    func stopPlayback()
}

extension LessonRecordingDevice {
    // 旧录音替身可以继续只提供 onUpdate；真实设备必须覆写为硬件读数。
    var currentDuration: TimeInterval? { nil }
}

/// 只处理本机录音和回放，不负责上传、文件删除或页面的生命周期。
/// 每次录音都有独立文件，stop、出错和 deinit 都不会删除它，上传失败后仍可重试。
/// AVAudioSession 是整个 App 共享的资源：模型应在使用本设备前停止课程音频和 TTS。
@MainActor
final class LessonRecorder: NSObject, LessonRecordingDevice {
    /// .m4a 是 MPEG-4 音频容器，内部使用 AAC 编码；上传时使用这个 MIME 类型。
    static let mimeType = "audio/mp4"

    var onUpdate: ((TimeInterval, Float) -> Void)?
    var onPlaybackFinished: (() -> Void)?
    var onFailure: ((String) -> Void)?

    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    // 录音停止后仍保存 URL，让模型在中断回调里再次调用 stop 时也能验证同一个文件。
    // 这只是文件位置，不表示文件归设备所有；删除和重录清理由模型决定。
    private var recordingURL: URL?
    private var meterTimer: Timer?
    private var recordingGeneration: UUID?
    private var interruptionObserver: NSObjectProtocol?
    private var sessionGeneration: UUID?
    private var ownsAudioSession = false
    private var stoppedDuration: TimeInterval?
    private let directoryProvider: (() throws -> URL)?

    /// 聊天可注入自己独占的目录，默认课文路径保持原样；设备仍只负责创建本轮文件。
    init(directoryProvider: (() throws -> URL)? = nil) {
        self.directoryProvider = directoryProvider
        super.init()
    }

    var currentDuration: TimeInterval? { recorder?.currentTime ?? stoppedDuration }

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// iOS 在请求麦克风权限前要求 Info.plist 含有用途说明，否则会直接终止 App。
    /// 本文件不能代替工程配置；缺少配置时返回 false，start 则给出明确的可捕获错误。
    private var hasMicrophoneUsageDescription: Bool {
        guard let description = Bundle.main.object(
            forInfoDictionaryKey: "NSMicrophoneUsageDescription"
        ) as? String else { return false }
        return !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func requestPermission() async -> Bool {
        guard hasMicrophoneUsageDescription else { return false }
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            return true
        case .denied:
            return false
        case .undetermined:
            // 系统的权限回调不保证在主线程。continuation 只负责恢复异步函数，
            // 恢复后的代码会继续遵守本方法的 MainActor 隔离，不在回调里修改界面。
            return await withCheckedContinuation { continuation in
                session.requestRecordPermission { granted in
                    continuation.resume(returning: granted)
                }
            }
        @unknown default:
            return false
        }
    }

    func start() throws -> URL {
        guard recorder == nil else {
            throw Failure(message: "正在录音，请先停止当前录音。")
        }
        guard hasMicrophoneUsageDescription else {
            throw Failure(message: "缺少麦克风用途说明，请在 Info.plist 配置 NSMicrophoneUsageDescription。")
        }
        // start 是同步方法，不弹权限框；模型应先 await requestPermission()。
        guard AVAudioSession.sharedInstance().recordPermission == .granted else {
            throw Failure(message: "尚未获得麦克风权限，请允许访问麦克风后重试。")
        }

        stopPlayback()
        let url = try makeRecordingURL()
        do {
            try activateAudioSession(forRecording: true)
            // 单声道适合口语录音。44.1 kHz / 64 kbps 的 AAC 可以兼顾清晰度和上传体积。
            // 文件扩展名决定容器；AVFormatIDKey 决定容器内实际使用的音频编码。
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 64_000,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let device = try AVAudioRecorder(url: url, settings: settings)
            recorder = device
            stoppedDuration = nil
            recordingURL = url
            device.delegate = self
            device.isMeteringEnabled = true
            guard device.prepareToRecord(), device.record() else {
                throw Failure(message: "无法启动录音，请检查麦克风是否被其他应用占用。")
            }
            startMeterUpdates()
            return url
        } catch {
            // 启动失败时 URL 尚未返回给调用方，没有模型能够接管或清理这个文件。
            // 先停止硬件，再仅删除本次失败创建的文件；已成功录制的旧草稿不受影响。
            finishRecordingHardware()
            releaseAudioSession()
            try? FileManager.default.removeItem(at: url)
            if recordingURL == url { recordingURL = nil }
            throw error
        }
    }

    func stop() throws {
        // 先停止写入，让系统补齐 .m4a 的容器信息，再读取和验证文件。
        // 主动停止前先解除 delegate 并清空身份，正常 stop 不会被迟到的回调误报为失败。
        if recorder != nil {
            finishRecordingHardware()
            releaseAudioSession()
        }
        guard let url = recordingURL else {
            throw Failure(message: "没有可保存的录音。")
        }
        // 重复 stop 只重新验证文件，不会停止随后启动的回放，也不会再次发送失败回调。
        try validateRecording(at: url)
    }

    func play(url: URL) throws {
        guard recorder == nil else {
            throw Failure(message: "请先停止录音，再回放录音文件。")
        }
        guard url.isFileURL else {
            throw Failure(message: "录音回放只支持本地文件。")
        }
        stopPlayback()
        do {
            try validateRecording(at: url)
            try activateAudioSession(forRecording: false)
            let device = try AVAudioPlayer(contentsOf: url)
            player = device
            device.delegate = self
            device.numberOfLoops = 0
            guard device.prepareToPlay(), device.play() else {
                throw Failure(message: "无法开始回放录音，请重试。")
            }
        } catch {
            stopPlayback()
            // AVAudioPlayer 初始化本身也可能抛错，此时 player 尚未赋值，stopPlayback 会直接返回。
            // 因此还要单独释放一次会话；释放方法可以重复调用，不会影响其他设备的会话。
            releaseAudioSession()
            // 同步失败只通过 throws 返回，避免模型同时收到异常和 onFailure 而重复处理。
            throw error
        }
    }

    func stopPlayback() {
        // 没有本设备的播放器就不动共享会话，尤其不能意外停掉正在进行的录音。
        guard let device = player else { return }
        player = nil
        device.delegate = nil
        device.stop()
        releaseAudioSession()
        // 只有自然播放结束才调用 onPlaybackFinished，用户主动停止不算播完。
    }

    private func makeRecordingURL() throws -> URL {
        var directory: URL
        if let provider = directoryProvider {
            directory = try provider()
        } else {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            )
            directory = support.appendingPathComponent("LessonRecordings", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Application Support 不会像临时目录那样被系统随意清理。排除备份作用于整个子目录，
        // 其下后续生成的录音也不进入 iCloud / 设备备份；设置失败时不继续创建录音。
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        return directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
    }

    private func validateRecording(at url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw Failure(message: "录音文件为空或不存在，请重新录音。")
        }
        // .m4a 即使只有容器头也可能占用若干字节，因此“文件大小大于 0”还不够。
        // 除了确认存在音频帧，还实际解码一小段，避免把只有文件头的录音交给上传层。
        let audio = try AVAudioFile(forReading: url)
        guard audio.length > 0, audio.processingFormat.sampleRate.isFinite,
              audio.processingFormat.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1) else {
            throw Failure(message: "录音没有有效音频，请重新录音。")
        }
        try audio.read(into: buffer, frameCount: 1)
        guard buffer.frameLength > 0 else {
            throw Failure(message: "录音无法解码，请重新录音。")
        }
    }

    private func startMeterUpdates() {
        meterTimer?.invalidate()
        let generation = UUID()
        recordingGeneration = generation
        // RunLoop 持有 Timer，Timer 不能再强持有 self，否则页面退出后录音设备无法释放。
        // Task 也使用弱引用；计时器取消前已经排队的任务由 generation 校验拦截。
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.recordingGeneration == generation,
                      let device = self.recorder, device.isRecording else { return }
                device.updateMeters()
                let decibels = device.averagePower(forChannel: 0)
                // averagePower 返回 dBFS，通常在 -160...0 之间。低于 -60 dB 当作静音，
                // 其余换算为线性幅度，再限制到 0...1，避免无穷值或噪声使界面越界。
                let meter: Float
                if decibels.isFinite, decibels > -60 {
                    meter = min(1, max(0, pow(10, decibels / 20)))
                } else {
                    meter = 0
                }
                let time = device.currentTime
                let elapsed = time.isFinite ? max(0, time) : 0
                // 不在设备层写死 120 秒，也不用 record(forDuration:)。
                // 模型收到 elapsed 后自行决定何时 stop，包括时长上限和进入后台。
                self.onUpdate?(elapsed, meter)
            }
        }
        meterTimer = timer
        // common 模式让用户滚动页面时也能继续更新；100 ms 是调度间隔，并非硬实时保证。
        RunLoop.main.add(timer, forMode: .common)
    }

    private func finishRecordingHardware() {
        meterTimer?.invalidate()
        meterTimer = nil
        recordingGeneration = nil
        let device = recorder
        // stop 后 AVAudioRecorder.currentTime 可能归零，因此在停止硬件前保存最终时长。
        if let device = device { stoppedDuration = device.currentTime }
        recorder = nil
        device?.delegate = nil
        device?.stop()
    }

    private func activateAudioSession(forRecording: Bool) throws {
        let session = AVAudioSession.sharedInstance()
        if forRecording {
            // playAndRecord 支持麦克风输入；defaultToSpeaker 避免切换回放时默认走听筒。
            try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
        } else {
            try session.setCategory(.playback, mode: .spokenAudio)
        }
        try session.setActive(true)
        ownsAudioSession = true

        let generation = UUID()
        sessionGeneration = generation
        // 每次激活会话都登记新的代次。即使旧通知已经排入 MainActor 队列，
        // 它也不能停止下一次录音或下一段回放。
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] notification in
            guard let rawValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: rawValue) == .began else { return }
            Task { @MainActor [weak self] in
                guard let self = self, self.sessionGeneration == generation,
                      self.ownsAudioSession else { return }
                // 来电等中断发生后不自动续录；先关闭文件和设备，再通知模型更新状态。
                // 模型可以再次 stop 验证并保留已有内容，之后自行决定重录还是上传。
                if self.recorder != nil {
                    self.failRecording("录音被系统音频中断，已保留录音文件。")
                } else {
                    self.stopPlayback()
                    self.onFailure?("回放被系统音频中断，请重新播放。")
                }
            }
        }
    }

    private func releaseAudioSession() {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        interruptionObserver = nil
        sessionGeneration = nil
        guard ownsAudioSession else { return }
        // 只释放本设备成功激活的会话；notifyOthersOnDeactivation 允许其他应用恢复声音。
        // 中断时系统可能已经停用会话，释放失败不能掩盖录音的原始错误或删除已保存的文件。
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        ownsAudioSession = false
    }

    private func failRecording(_ message: String) {
        var failureMessage = message
        do {
            try stop()
        } catch {
            // 文件无效时仍保留原文件，但明确告诉模型不能把它当作成功录音上传。
            failureMessage += " " + error.localizedDescription
        }
        // 必须在清理后才回调：模型可能在这个闭包里立刻调用 stop 或开始新的录音。
        onFailure?(failureMessage)
    }

    deinit {
        // deinit 不调用 MainActor 隔离的辅助方法，直接释放本对象持有的系统资源。
        // 解除 delegate 和观察者后再停止，既避免循环引用，也不触发页面已销毁后的回调。
        meterTimer?.invalidate()
        if let observer = interruptionObserver { NotificationCenter.default.removeObserver(observer) }
        recorder?.delegate = nil
        recorder?.stop()
        player?.delegate = nil
        player?.stop()
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        // 不调用 deleteRecording 或 removeItem；录音文件的生命周期由模型管理。
    }
}

extension LessonRecorder: AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    // Objective-C delegate 不承诺在 MainActor 上调用，因此入口显式 nonisolated。
    // 先把事件投递到 MainActor，再比较系统对象身份，所有状态读写都在同一个 actor 内。
    // Task 暂时保留回调的系统对象，可防止它提前释放后地址被新对象复用；self 始终弱引用。
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self = self, self.recorder === recorder else { return }
            // 本设备没有录制时限，所以仍处于活动状态却收到结束通知属于意外停止。
            // 用户正常 stop 已经清空 self.recorder，绝不会走到这里产生失败通知。
            self.failRecording(flag ? "录音意外结束，已保留录音文件。" : "录音未能正常完成，已保留录音文件。")
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        let message = error.map { "录音编码失败：" + $0.localizedDescription } ?? "录音编码失败，请重试。"
        Task { @MainActor [weak self] in
            guard let self = self, self.recorder === recorder else { return }
            self.failRecording(message)
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self = self, self.player === player else { return }
            self.stopPlayback()
            if flag {
                self.onPlaybackFinished?()
            } else {
                self.onFailure?("录音回放未能正常完成，请重试。")
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        let message = error.map { "录音回放解码失败：" + $0.localizedDescription } ?? "录音回放解码失败，请重试。"
        Task { @MainActor [weak self] in
            guard let self = self, self.player === player else { return }
            self.stopPlayback()
            self.onFailure?(message)
        }
    }
}

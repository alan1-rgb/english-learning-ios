import AVFoundation
import Foundation
import Speech

/// 聊天专用录音器：麦克风只采集一次，同一份 PCM 同时写入 AAC 文件和送给本机 Speech。
/// 课文继续使用 LessonRecorder；这里的识别结果只是预览，最终上传和发送仍由原模型负责。
@MainActor
final class ChatLiveRecorder: LessonRecordingDevice, ChatLivePreviewRecording {
    var onUpdate: ((TimeInterval, Float) -> Void)?
    var onPlaybackFinished: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var onPreview: ((String, String?) -> Void)?

    private var engine: AVAudioEngine?
    // 启动失败可能发生在安装 tap 之前；只有安装成功才可移除，避免触发框架内部断言。
    private var hasInputTap = false
    private var lastPreview = ""
    private var capture: ChatAudioCapture?
    private var recordingURL: URL?
    private var generation = UUID()
    private var recognitionTask: SFSpeechRecognitionTask?
    private var permissionTask: Task<Void, Never>?
    private var recognizer: SFSpeechRecognizer?
    private var timer: Timer?
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var ownsSession = false
    private var stoppedDuration: TimeInterval?
    private let playback = LessonRecorder()

    init() {
        // 聊天当前通过独立播放器回放；仍完整实现共享协议，未来调用 play 也可正常结束和报错。
        playback.onPlaybackFinished = { [weak self] in self?.onPlaybackFinished?() }
        playback.onFailure = { [weak self] in self?.onFailure?($0) }
    }

    var currentDuration: TimeInterval? { capture?.snapshot().elapsed ?? stoppedDuration }

    func requestPermission() async -> Bool {
        guard let description = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
              !description.isEmpty else { return false }
        let session = AVAudioSession.sharedInstance()
        let microphoneGranted: Bool
        switch session.recordPermission {
        case .granted: microphoneGranted = true
        case .denied: microphoneGranted = false
        case .undetermined:
            microphoneGranted = await withCheckedContinuation { continuation in
                session.requestRecordPermission { continuation.resume(returning: $0) }
            }
        @unknown default: microphoneGranted = false
        }
        guard microphoneGranted, !Task.isCancelled else { return false }
        // 两个系统权限弹窗都放在模型的 permission 阶段，页面可豁免弹窗引起的短暂 inactive。
        // 若用户在等待中松手，模型会取消任务并废弃代次，迟到授权不能重新打开麦克风。
        if let usage = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") as? String,
           !usage.isEmpty, SFSpeechRecognizer.authorizationStatus() == .notDetermined,
           SFSpeechRecognizer(locale: Locale(identifier: "en-US"))?.supportsOnDeviceRecognition == true {
            _ = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        // 识别权限只影响预览；录音权限允许就仍可使用原有松手后转写。
        return !Task.isCancelled
    }

    func start() throws -> URL {
        guard engine == nil, AVAudioSession.sharedInstance().recordPermission == .granted else {
            throw Failure("麦克风不可用，请允许访问麦克风并结束上一段录音。")
        }
        playback.stopPlayback()
        let url = try ChatRecordingFile.directory().appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        let attempt = UUID()
        generation = attempt
        stoppedDuration = nil
        lastPreview = ""
        do {
            try AudioSessionCoordinator.shared.activate(
                category: .playAndRecord,
                mode: .default,
                options: .defaultToSpeaker
            )
            ownsSession = true
            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
                throw Failure("麦克风没有有效音频格式，请重新录音。")
            }
            // AVAudioFile 按输入格式接收 PCM，再编码为 AAC/m4a；采样率遵从当前麦克风路由。
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderBitRateKey: 64_000
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            let capture = ChatAudioCapture(file: file, sampleRate: format.sampleRate)
            self.capture = capture
            recordingURL = url
            input.installTap(onBus: 0, bufferSize: 1_024, format: format) { buffer, _ in
                // 音频回调不运行在主线程。它只接触加锁的采集对象，不直接更新 SwiftUI 状态。
                capture.append(buffer)
            }
            hasInputTap = true
            engine.prepare()
            try engine.start()
            observeInterruptions(attempt: attempt)
            startMeter(attempt: attempt)
            startPreview(attempt: attempt)
            return url
        } catch {
            closeHardware()
            recordingURL = nil
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func stop() throws {
        // 先撤销 tap 并关闭写入，再验证文件。重复 stop 只验证同一个已关闭文件，支持中断保留。
        let writeError = capture?.snapshot().error
        closeHardware()
        if let writeError = writeError { throw Failure("录音写入失败：\(writeError)") }
        guard let url = recordingURL else { throw Failure("没有可保存的录音。") }
        let audio = try AVAudioFile(forReading: url)
        guard audio.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1) else {
            throw Failure("录音没有有效音频，请重新录音。")
        }
        try audio.read(into: buffer, frameCount: 1)
        guard buffer.frameLength > 0 else { throw Failure("录音无法解码，请重新录音。") }
    }

    func play(url: URL) throws {
        guard engine == nil else { throw Failure("请先结束录音，再回放。") }
        try playback.play(url: url)
    }

    func stopPlayback() { playback.stopPlayback() }

    private func startPreview(attempt: UUID) {
        // 英语学习默认识别英语；本地模型或权限不可用时不调用 Apple 的云端识别服务。
        guard let usage = Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") as? String,
              !usage.isEmpty else {
            onPreview?("", "本机实时预览不可用，松开后仍可识别文字。")
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            onPreview?("", "本机英语识别暂不可用，松开后仍可识别文字。")
            return
        }
        self.recognizer = recognizer
        permissionTask = Task { [weak self] in
            // 此处只读取授权结果，绝不在已经录音时弹权限框。
            let status = SFSpeechRecognizer.authorizationStatus()
            guard let self = self, self.generation == attempt, self.engine != nil, !Task.isCancelled else { return }
            guard status == .authorized else {
                self.onPreview?("", "未开启本机语音识别，松开后仍可识别文字。")
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            self.capture?.setRecognitionRequest(request)
            self.onPreview?("", "请继续说话，正在本机识别…")
            self.recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                // 先复制普通值再跨回主线程，避免把框架回调对象传入界面层。
                let text = result?.bestTranscription.formattedString
                let isFinal = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor [weak self] in
                    guard let self = self, self.generation == attempt, self.engine != nil else { return }
                    if let text = text {
                        self.lastPreview = text
                        self.onPreview?(text, nil)
                    }
                    if failed || isFinal {
                        // Speech 可能提前结束（如静音或时限），只停止预览，录音文件继续写入。
                        // 保留最后文字供阅读，并明确后续仍以松手后的识别结果为准。
                        self.capture?.setRecognitionRequest(nil)
                        self.onPreview?(self.lastPreview, "实时预览已暂停，松开后识别完整录音。")
                    }
                }
            }
        }
    }

    private func startMeter(attempt: UUID) {
        // 方案 B 8.3 节：采样刷新率升级为 20Hz（50ms），配合 EMA 平滑与 Canvas 绘制流畅波形，
        // 同时完整保留 `generation` 代次校验，彻底杜绝释放后的迟到回调污染下一轮录音。
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.generation == attempt, let capture = self.capture else { return }
                let value = capture.snapshot()
                if let error = value.error {
                    self.onFailure?("录音写入失败：\(error)")
                } else {
                    self.onUpdate?(value.elapsed, value.level)
                }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func observeInterruptions(attempt: UUID) {
        let session = AVAudioSession.sharedInstance()
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  raw == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in
                guard let self = self, self.generation == attempt, self.engine != nil else { return }
                self.onFailure?("录音被系统音频中断，已保留录音文件。")
            }
        }
        routeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.generation == attempt, self.engine != nil else { return }
                // 蓝牙或有线麦克风改变采样格式时不能继续往旧格式文件写入，也不自动续录。
                self.onFailure?("麦克风连接已变化，录音已保留，请重新录音或重试。")
            }
        }
    }

    private func closeHardware() {
        generation = UUID()
        permissionTask?.cancel()
        permissionTask = nil
        timer?.invalidate()
        timer = nil
        if let observer = interruptionObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = routeObserver { NotificationCenter.default.removeObserver(observer) }
        interruptionObserver = nil
        routeObserver = nil
        if let engine = engine {
            engine.stop()
            if hasInputTap { engine.inputNode.removeTap(onBus: 0) }
        }
        hasInputTap = false
        engine = nil
        if let capture = capture {
            stoppedDuration = capture.snapshot().elapsed
            capture.close()
        }
        capture = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        recognizer = nil
        if ownsSession {
            AudioSessionCoordinator.shared.scheduleDeactivate()
            ownsSession = false
        }
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    deinit {
        // 模型正常离页先 suspend；这里只兜底释放硬件，不删除由模型所有的失败录音。
        permissionTask?.cancel()
        timer?.invalidate()
        if let observer = interruptionObserver { NotificationCenter.default.removeObserver(observer) }
        if let observer = routeObserver { NotificationCenter.default.removeObserver(observer) }
        engine?.stop()
        if hasInputTap { engine?.inputNode.removeTap(onBus: 0) }
        capture?.close()
        recognitionTask?.cancel()
        if ownsSession { AudioSessionCoordinator.shared.scheduleDeactivate() }
    }
}

/// 音频线程和主线程共用的最小数据容器；锁保护文件关闭、识别请求替换及计数读取。
/// append 同步使用框架提供的 buffer，不把可能被复用的音频内存交给异步 Task。
private final class ChatAudioCapture {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let sampleRate: Double
    private var frames: AVAudioFramePosition = 0
    private var level: Float = 0
    private var error: String?

    init(file: AVAudioFile, sampleRate: Double) {
        self.file = file
        self.sampleRate = sampleRate
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let file = file, error == nil else { return }
        do {
            try file.write(from: buffer)
            frames += AVAudioFramePosition(buffer.frameLength)
            if let channel = buffer.floatChannelData?.pointee, buffer.frameLength > 0 {
                var sum: Float = 0
                for index in 0..<Int(buffer.frameLength) {
                    let sample = channel[index * buffer.stride]
                    sum += sample * sample
                }
                let rms = sqrt(sum / Float(buffer.frameLength))
                level = rms.isFinite ? min(1, max(0, rms)) : 0
            }
            request?.append(buffer)
        } catch {
            self.error = error.localizedDescription
        }
    }

    func setRecognitionRequest(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        defer { lock.unlock() }
        request?.endAudio()
        request = newRequest
    }

    func snapshot() -> (elapsed: TimeInterval, level: Float, error: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (Double(frames) / sampleRate, level, error)
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        request?.endAudio()
        request = nil
        // 释放最后一个 AVAudioFile 引用会补齐 AAC 容器；随后主线程才可以打开文件验证或上传。
        file = nil
    }
}

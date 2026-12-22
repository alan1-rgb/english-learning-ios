import AudioToolbox
import AVFoundation
import Foundation

/// 网络层只交付字节；这个协议让测试用假播放器区分“下载完成”和“声音播完”。
@MainActor
protocol TTSStreamingAudio: AnyObject {
    var onStarted: (() -> Void)? { get set }
    var onFinished: (() -> Void)? { get set }
    var onFailure: (() -> Void)? { get set }
    func append(_ data: Data) async throws
    func finish() async throws
    func play()
    func dispose()
}

/// 使用系统 AudioFileStream 增量解析 MP3/WAV，再由 AudioQueue 解码播放。
/// 不需要第三方解码器、临时 HTTP 服务或把 POST 请求改成带文本的 GET。
@MainActor
final class TTSSystemAudio: TTSStreamingAudio {
    var onStarted: (() -> Void)?
    var onFinished: (() -> Void)?
    var onFailure: (() -> Void)?
    private var disposed = false
    private var ownsSession = false
    private let audioSession: AudioSessionCoordinator
    private var engine: TTSAudioEngine!

    init(audioSession: AudioSessionCoordinator = .shared) {
        self.audioSession = audioSession
        // 先完成 Swift 对象初始化，再安装弱引用回调；避免 C 资源反过来长期持有页面。
        engine = TTSAudioEngine { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self = self, !self.disposed else { return }
                switch event {
                case .started: self.onStarted?()
                case .finished: self.onFinished?()
                case .failed: self.onFailure?()
                }
            }
        }
    }

    func append(_ data: Data) async throws { try await engine.append(data) }
    func finish() async throws { try await engine.finish() }

    func play() {
        guard !disposed else { return }
        do {
            // 预合成不激活声音会话，只有队列放行当前组时才激活；统一经由协调器取消旧的延迟停用。
            try audioSession.activate(category: .playback, mode: .spokenAudio)
            ownsSession = true
            engine.play()
        } catch { onFailure?() }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        engine.dispose()
        if ownsSession {
            // 绝不在主线程同步调用 AVAudioSession.setActive(false)，统一交由协调器后台延迟停用。
            audioSession.scheduleDeactivate()
            ownsSession = false
        }
        onStarted = nil
        onFinished = nil
        onFailure = nil
    }

    deinit {
        // 正常生命周期由 dispose 清理；销毁同样异步释放 C 音频资源并由协调器延迟停用会话。
        engine.dispose()
        if ownsSession {
            audioSession.scheduleDeactivate()
        }
    }
}

/// C 音频回调不在 MainActor 上。所有状态都收口到专用串行队列，UI 只收事件。
/// @unchecked Sendable 的依据：C 句柄仅在 `worker` 串行队列读写，跨线程销毁标记 `disposedFlag` 由 `stateLock` 保护。
final class TTSAudioEngine: @unchecked Sendable {
    enum Event { case started, finished, failed }
    private let worker: DispatchQueue
    private let event: (Event) -> Void
    /// 可选的释放完成回调钩子，默认 nil；用于单元测试确认异步销毁确实在后台队列执行完毕。
    private let onDisposeOnWorker: (() -> Void)?
    /// 轻量互斥锁，专门保护跨线程共享的 `disposedFlag`，让主线程调用 `dispose()` 立即阻断所有后续事件且绝不阻塞。
    private let stateLock = NSLock()
    private var disposedFlag = false
    private var stream: AudioFileStreamID?
    private var audioQueue: AudioQueueRef?
    private var format = AudioStreamBasicDescription()
    private var pendingBuffers = 0
    private var requested = false
    private var started = false
    private var ended = false
    private var draining = false
    private var failure: OSStatus = noErr

    /// 跨线程安全读取是否已销毁标记。
    var isDisposed: Bool {
        stateLock.lock()
        let value = disposedFlag
        stateLock.unlock()
        return value
    }

    init(
        worker: DispatchQueue = DispatchQueue(label: "english-learning.tts.audio"),
        onDisposeOnWorker: (() -> Void)? = nil,
        event: @escaping (Event) -> Void
    ) {
        self.worker = worker
        self.onDisposeOnWorker = onDisposeOnWorker
        self.event = event
    }

    /// 向外部发送状态事件；若已被 `dispose()` 阻断则静默丢弃，避免释放后继续回调 UI。
    private func emit(_ value: Event) {
        guard !isDisposed else { return }
        event(value)
    }

    func append(_ data: Data) async throws {
        guard !isDisposed else { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            worker.async {
                do {
                    guard !self.isDisposed else { throw CancellationError() }
                    if self.stream == nil {
                        try self.check(AudioFileStreamOpen(
                            Unmanaged.passUnretained(self).toOpaque(), Self.propertyCallback,
                            Self.packetCallback, 0, &self.stream
                        ))
                    }
                    guard let stream = self.stream else { throw APIError.invalidResponse }
                    let status = data.withUnsafeBytes { bytes in
                        AudioFileStreamParseBytes(stream, UInt32(bytes.count), bytes.baseAddress!, [])
                    }
                    try self.check(status)
                    try self.check(self.failure)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func finish() async throws {
        guard !isDisposed else { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            worker.async {
                do {
                    guard !self.isDisposed else { throw CancellationError() }
                    // 有响应体不等于有可解码音频，例如只有 ID3 标签的 MP3 必须报错。
                    guard self.audioQueue != nil else { throw APIError.invalidResponse }
                    self.ended = true
                    self.drainIfNeeded()
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func play() {
        guard !isDisposed else { return }
        worker.async {
            guard !self.isDisposed, !self.requested else { return }
            self.requested = true
            self.startIfPossible()
        }
    }

    func dispose() {
        // 关键设计（避免主线程死锁）：
        // 1. 先在轻量锁下置位 disposedFlag，调用方（主线程）立即返回，且后续所有事件回调立刻被阻断；
        // 2. 通过 worker.async（绝不再用 worker.sync）在后台串行队列销毁 AudioQueue 与 AudioFileStream；
        // 3. 闭包强持有 self，保证在 AudioQueueDispose(queue, true) 与 AudioFileStreamClose(stream) 彻底完成前，
        //    本对象不会被提前释放，杜绝 C 回调访问悬垂指针。
        stateLock.lock()
        guard !disposedFlag else {
            stateLock.unlock()
            return
        }
        disposedFlag = true
        stateLock.unlock()

        worker.async {
            if let queue = self.audioQueue {
                AudioQueueStop(queue, true)
                AudioQueueDispose(queue, true)
            }
            self.audioQueue = nil
            if let stream = self.stream {
                AudioFileStreamClose(stream)
            }
            self.stream = nil
            self.onDisposeOnWorker?()
        }
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw APIError.invalidResponse }
    }

    private func startIfPossible() {
        guard !isDisposed, requested, !started, pendingBuffers > 0, let queue = audioQueue else { return }
        if AudioQueueStart(queue, nil) == noErr {
            started = true
            emit(.started)
            // 预合成可能早已收到 EOF；等真正轮到播放时，也要补发排空指令。
            drainIfNeeded()
        } else { emit(.failed) }
    }

    private func drainIfNeeded() {
        guard !isDisposed, ended, started, !draining, let queue = audioQueue else { return }
        draining = true
        // EOF 就通知解码器排空，不能先等 buffer 全部返回：压缩音频的尾包本身可能
        // 正在等“不会再有输入”的信号。非立即停止仍会播放完已经入队的所有样本，
        // 真正的 finished 等 IsRunning 变为 0 再发出，绝不把网络 EOF 当成播完。
        if AudioQueueStop(queue, false) != noErr { emit(.failed) }
    }

    private func receivePackets(bytes: UInt32, packets: UInt32, data: UnsafeRawPointer,
                                descriptions: UnsafeMutablePointer<AudioStreamPacketDescription>?) {
        guard !isDisposed, failure == noErr, let stream = stream else { return }
        if audioQueue == nil {
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            failure = AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_DataFormat, &size, &format)
            guard failure == noErr else { return }
            failure = AudioQueueNewOutput(
                &format, Self.outputCallback, Unmanaged.passUnretained(self).toOpaque(),
                nil, nil, 0, &audioQueue
            )
            guard failure == noErr, let queue = audioQueue else { return }
            failure = AudioQueueAddPropertyListener(
                queue, kAudioQueueProperty_IsRunning, Self.runningCallback, Unmanaged.passUnretained(self).toOpaque()
            )
            // 部分格式附带解码配置；MP3/WAV 通常没有，查询不到时无需设置。
            var cookieSize: UInt32 = 0
            if AudioFileStreamGetPropertyInfo(stream, kAudioFileStreamProperty_MagicCookieData, &cookieSize, nil) == noErr,
               cookieSize > 0 {
                var cookie = Data(count: Int(cookieSize))
                let status = cookie.withUnsafeMutableBytes { buffer -> OSStatus in
                    let read = AudioFileStreamGetProperty(stream, kAudioFileStreamProperty_MagicCookieData,
                                                         &cookieSize, buffer.baseAddress!)
                    guard read == noErr else { return read }
                    return AudioQueueSetProperty(queue, kAudioQueueProperty_MagicCookie, buffer.baseAddress!, cookieSize)
                }
                if status != noErr { failure = status; return }
            }
        }
        guard failure == noErr, let queue = audioQueue, bytes > 0 else { return }
        var buffer: AudioQueueBufferRef?
        failure = AudioQueueAllocateBuffer(queue, bytes, &buffer)
        guard failure == noErr, let buffer = buffer else { return }
        memcpy(buffer.pointee.mAudioData, data, Int(bytes))
        buffer.pointee.mAudioDataByteSize = bytes
        // AudioQueue 会在返回前复制 packet 描述，不保存 parser 提供的临时指针。
        failure = AudioQueueEnqueueBuffer(queue, buffer, descriptions == nil ? 0 : packets, descriptions)
        guard failure == noErr else {
            AudioQueueFreeBuffer(queue, buffer)
            return
        }
        pendingBuffers += 1
        startIfPossible()
    }

    // parser 回调由 ParseBytes 同步触发，本来就在 worker 上，不再次派发。
    private static let propertyCallback: AudioFileStream_PropertyListenerProc = { _, _, _, _ in }
    private static let packetCallback: AudioFileStream_PacketsProc = { context, bytes, packets, data, descriptions in
        let engine = Unmanaged<TTSAudioEngine>.fromOpaque(context).takeUnretainedValue()
        engine.receivePackets(bytes: bytes, packets: packets, data: data, descriptions: descriptions)
    }
    private static let outputCallback: AudioQueueOutputCallback = { context, _, buffer in
        guard let context = context else { return }
        let engine = Unmanaged<TTSAudioEngine>.fromOpaque(context).takeUnretainedValue()
        engine.worker.async {
            guard !engine.isDisposed, let queue = engine.audioQueue else { return }
            AudioQueueFreeBuffer(queue, buffer)
            engine.pendingBuffers -= 1
            engine.drainIfNeeded()
        }
    }
    private static let runningCallback: AudioQueuePropertyListenerProc = { context, _, _ in
        guard let context = context else { return }
        let engine = Unmanaged<TTSAudioEngine>.fromOpaque(context).takeUnretainedValue()
        engine.worker.async {
            guard !engine.isDisposed, engine.draining, let queue = engine.audioQueue else { return }
            var running: UInt32 = 1
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioQueueGetProperty(queue, kAudioQueueProperty_IsRunning, &running, &size) == noErr, running == 0 {
                engine.emit(.finished)
            }
        }
    }
}

import Foundation

/// 能力接口只公开 configured，不在客户端保存或展示提供商配置。
struct TTSStatus: Decodable { let configured: Bool }

struct TTSService {
    let client: APIClient

    func status() async throws -> Bool {
        let response: TTSStatus = try await client.send(path: "api/v1/tts/status")
        return response.configured
    }

    @MainActor
    func prepare(text: String, started: @escaping () -> Void, done: @escaping () -> Void,
                 failed: @escaping () -> Void) -> any TTSPlaybackGroup {
        prepareDiagnosed(text: text, started: started, done: done, failed: { _ in failed() })
    }

    /// 新的朗读入口保留错误类别，旧的词典调用仍可使用无参数失败回调。
    @MainActor
    func prepareDiagnosed(text: String, started: @escaping () -> Void, done: @escaping () -> Void,
                          failed: @escaping (TTSFailure) -> Void) -> any TTSPlaybackGroup {
        TTSNetworkGroup(
            audio: TTSSystemAudio(),
            stream: { receive in try await client.streamSpeech(text: text, receive: receive) },
            started: started, done: done, failed: {}, diagnosedFailure: failed
        )
    }
}

/// 每组拥有独立的下载任务与播放器。构造即下载，play 只打开音频闸门，dispose 可重复调用。
/// 网络 EOF 只告诉解码器输入结束；done 唯一来源是播放器真正排空声音的回调。
@MainActor
final class TTSNetworkGroup: TTSPlaybackGroup {
    typealias Stream = (@escaping (Data) async throws -> Void) async throws -> Void
    private let audio: any TTSStreamingAudio
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var disposed = false
    private var requested = false
    private let failed: () -> Void
    private let diagnosedFailure: ((TTSFailure) -> Void)?

    init(audio: any TTSStreamingAudio, stream: @escaping Stream,
         started: @escaping () -> Void, done: @escaping () -> Void, failed: @escaping () -> Void,
         // 后端 Fish 高峰期可能接近 29 秒；客户端必须略高于后端 30 秒总时限。
         timeoutNanoseconds: UInt64 = 35_000_000_000,
         diagnosedFailure: ((TTSFailure) -> Void)? = nil) {
        self.audio = audio
        self.failed = failed
        self.diagnosedFailure = diagnosedFailure
        audio.onStarted = { [weak self] in
            guard let self = self, !self.disposed, self.requested else { return }
            started()
        }
        audio.onFinished = { [weak self] in
            guard let self = self, !self.disposed, self.requested else { return }
            done()
        }
        audio.onFailure = { [weak self] in self?.fail(.audio) }
        // 不让 worker 闭包在 await 期间强持有 group；销毁 group 仍能取消挂起的下载。
        task = Task { [weak self, audio] in
            do {
                try await stream { data in
                    try Task.checkCancellation()
                    try await audio.append(data)
                }
                try Task.checkCancellation()
                self?.deadline?.cancel()
                self?.deadline = nil
                try await audio.finish()
            } catch {
                guard !Task.isCancelled else { return }
                // 不能把 HTTP、超时与解码错误全部丢成一个无参数失败事件。
                self?.fail(TTSFailure.classify(error))
            }
        }
        // URLSession 的 timeoutInterval 是无数据超时；另加总时限，避免慢流无限挂起。
        // EOF 后立即取消计时，正常长句的音频播放不受这 25 秒网络时限约束。
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: timeoutNanoseconds) }
            catch { return }
            self?.fail(.timeout)
        }
    }

    func play() {
        guard !disposed, !requested else { return }
        requested = true
        audio.play()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        task?.cancel()
        task = nil
        deadline?.cancel()
        deadline = nil
        audio.dispose()
    }

    private func fail(_ failure: TTSFailure) {
        guard !disposed else { return }
        dispose()
        if let diagnosedFailure = diagnosedFailure { diagnosedFailure(failure) }
        else { failed() }
    }

    deinit {
        task?.cancel()
        deadline?.cancel()
        // 正常播放由队列显式 dispose；意外释放时也安排在主 actor 上清理媒体对象。
        let audio = audio
        Task { @MainActor in audio.dispose() }
    }
}

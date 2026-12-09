import Foundation

/// 只保留可以安全展示的错误类别，不把服务端正文、地址或凭据带到页面。
/// 取消和登录失效必须停止；其余合成故障可以用设备上的系统声音继续朗读。
enum TTSFailure: Error, Equatable {
    case cancelled, unauthorized, checking, notConfigured, network, timeout, service, audio, localAudio

    static func classify(_ error: Error) -> TTSFailure {
        if let failure = error as? TTSFailure { return failure }
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError {
            if error.code == .cancelled { return .cancelled }
            return error.code == .timedOut ? .timeout : .network
        }
        if let error = error as? APIError {
            switch error {
            case .network(let underlying): return classify(underlying)
            case .http(let status, _, _):
                if status == 401 || status == 403 { return .unauthorized }
                return .service
            case .invalidResponse, .decoding: return .audio
            default: return .service
            }
        }
        return .audio
    }

    var allowsFallback: Bool { self != .cancelled && self != .unauthorized }

    var notice: String? {
        switch self {
        case .cancelled: return nil
        case .unauthorized: return "登录状态已失效或无朗读权限，请重新登录后重试。"
        case .checking: return "高质量朗读尚未就绪，已改用系统朗读。"
        case .notConfigured: return "高质量朗读尚未配置，已改用系统朗读。"
        case .network: return "朗读服务连接失败，已改用系统朗读。"
        case .timeout: return "高质量朗读请求超时，已改用系统朗读。"
        case .service: return "高质量朗读服务暂不可用，已改用系统朗读。"
        case .audio: return "高质量音频无法播放，已改用系统朗读。"
        case .localAudio: return "系统朗读也无法播放，请检查设备音频输出后重试。"
        }
    }
}

/// 聊天与课文共用同一套回落策略。configured 对页面表示“可以朗读”，
/// 服务端是否可用由本对象单独记录，因此服务未配置也不会把本地播放按钮禁用。
@MainActor
final class TTSReadingProvider {
    typealias RemotePrepare = (String, @escaping () -> Void, @escaping () -> Void,
                              @escaping (TTSFailure) -> Void) -> any TTSPlaybackGroup
    var onNotice: ((TTSFailure) -> Void)?
    private let remoteStatus: () async throws -> Bool
    private let remote: RemotePrepare
    private let local: TTSReadingModel.Prepare
    private var fallbackReason: TTSFailure? = .checking
    private var capabilityGeneration = UUID()
    var capabilityNotice: String? { fallbackReason?.notice }

    /// 离页时让未完成的查询失效，旧账号或旧页面的结果不能改变下一轮来源。
    func invalidateCapability() { capabilityGeneration = UUID() }

    init(status: @escaping () async throws -> Bool, remote: @escaping RemotePrepare,
         local: @escaping TTSReadingModel.Prepare) {
        remoteStatus = status
        self.remote = remote
        self.local = local
    }

    convenience init(service: TTSService) {
        self.init(status: service.status, remote: { text, started, done, failed in
            service.prepareDiagnosed(text: text, started: started, done: done, failed: failed)
        }, local: { text, started, done, failed in
            TTSLocalSpeechGroup(text: text, started: started, done: done, failed: failed)
        })
    }

    func status() async throws -> Bool {
        capabilityGeneration = UUID()
        let request = capabilityGeneration
        let reason: TTSFailure?
        do {
            let available = try await remoteStatus()
            try Task.checkCancellation()
            reason = available ? nil : .notConfigured
        } catch {
            let failure = TTSFailure.classify(error)
            guard failure.allowsFallback else { throw failure }
            reason = failure
        }
        // 页面模型还会检查查询代次；此处只在当前任务未取消时更新提供商选择。
        try Task.checkCancellation()
        guard request == capabilityGeneration else { throw CancellationError() }
        fallbackReason = reason
        return true
    }

    func prepare(_ text: String, started: @escaping () -> Void, done: @escaping () -> Void,
                 failed: @escaping () -> Void) -> any TTSPlaybackGroup {
        TTSFallbackGroup(text: text, initialReason: fallbackReason, remote: remote, local: local,
                         started: started, done: done, notice: { [weak self] failure in
            self?.onNotice?(failure)
        }, failed: failed)
    }
}

/// 一组文本最多由远端切到本地一次。预取组可以准备回落，但只有队列调用 play
/// 才能说话；替换前释放远端播放器，避免两个声音或两个音频会话同时争用扬声器。
@MainActor
final class TTSFallbackGroup: TTSPlaybackGroup {
    private var handle: (any TTSPlaybackGroup)?
    private var identity = UUID()
    private var disposed = false
    private var requested = false
    private var localMode = false
    private var reason: TTSFailure?
    private let text: String
    private let local: TTSReadingModel.Prepare
    private let started: () -> Void
    private let done: () -> Void
    private let notice: (TTSFailure) -> Void
    private let failed: () -> Void

    init(text: String, initialReason: TTSFailure?, remote: TTSReadingProvider.RemotePrepare,
         local: @escaping TTSReadingModel.Prepare, started: @escaping () -> Void,
         done: @escaping () -> Void, notice: @escaping (TTSFailure) -> Void, failed: @escaping () -> Void) {
        self.text = text
        self.local = local
        self.started = started
        self.done = done
        self.notice = notice
        self.failed = failed
        if let reason = initialReason { useLocal(reason) }
        else { install(remote) }
    }

    private func install(_ prepare: TTSReadingProvider.RemotePrepare) {
        let request = identity
        let prepared = prepare(text, { [weak self] in
            guard let self = self, !self.disposed, self.identity == request, self.requested else { return }
            self.started()
        }, { [weak self] in
            guard let self = self, !self.disposed, self.identity == request, self.requested else { return }
            self.done()
        }, { [weak self] failure in
            guard let self = self, !self.disposed, self.identity == request else { return }
            if !self.localMode && failure.allowsFallback { self.useLocal(failure) }
            else {
                self.dispose()
                // 主动取消不显示报错；本地失败也不能继续声称“已改用系统朗读”。
                self.failed()
                self.notice(failure)
            }
        })
        // 工厂可能在返回前同步失败，甚至已经创建本地句柄；旧句柄不能覆盖新句柄。
        guard !disposed, identity == request else { prepared.dispose(); return }
        handle = prepared
        if requested { prepared.play() }
    }

    private func useLocal(_ failure: TTSFailure) {
        identity = UUID()
        let previous = handle
        handle = nil
        previous?.dispose()
        localMode = true
        reason = failure
        if requested { notice(failure) }
        install { [local] text, started, done, failed in
            local(text, started, done, { failed(.localAudio) })
        }
    }

    func play() {
        guard !disposed, !requested else { return }
        requested = true
        if let reason = reason { notice(reason) }
        handle?.play()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        identity = UUID()
        let previous = handle
        handle = nil
        previous?.dispose()
    }
}

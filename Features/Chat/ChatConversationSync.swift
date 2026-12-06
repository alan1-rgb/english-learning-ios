import Foundation

/// 每个会话拥有一个同步器。它只重连只读订阅，绝不会自动重发用户的 POST。
/// 网络与等待函数可注入，测试可以精确控制断线、重放、GET 迟到和退避，无需真实服务器。
@MainActor
final class ChatConversationSync {
    typealias Stream = AsyncStream<Result<SSEEvent, APIError>>
    typealias Sleep = (UInt64) async throws -> Void

    private let fetch: () async throws -> ChatConversationDetail
    private let subscribe: (Int64?) throws -> SSEConnection
    private let sleep: Sleep
    private let conversationID: String
    var onSnapshot: (ChatConversationDetail) -> Void = { _ in }
    var onEvent: (ChatConversationEvent) -> Void = { _ in }
    var onResetPreviews: () -> Void = {}
    var onNotice: (String?) -> Void = { _ in }
    private(set) var lastSeq: Int64?
    private var task: Task<Void, Never>?
    private var connection: SSEConnection?
    private var generation = UUID()
    private var isActive = false
    private var retryDelay: UInt64 = 1_000_000_000

    init(conversationID: String, fetch: @escaping () async throws -> ChatConversationDetail,
         subscribe: @escaping (Int64?) throws -> SSEConnection,
         sleep: @escaping Sleep = { try await Task.sleep(nanoseconds: $0) }) {
        self.conversationID = conversationID
        self.fetch = fetch
        self.subscribe = subscribe
        self.sleep = sleep
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        generation = UUID()
        retryDelay = 1_000_000_000
        connect(generation)
    }

    @discardableResult
    func stop() -> Task<Void, Never>? {
        // 先换代再取消：即使 mock 或网络层迟到返回，旧任务也不能修改游标和当前页面。
        // 返回旧任务句柄，调用方需要等待清理完成时可以 await value，而无需猜测调度时序。
        isActive = false
        generation = UUID()
        connection?.cancel()
        connection = nil
        let stopped = task
        stopped?.cancel()
        task = nil
        return stopped
    }

    private func isCurrent(_ request: UUID) -> Bool {
        isActive && generation == request && !Task.isCancelled
    }

    private func connect(_ request: UUID) {
        let subscribe = self.subscribe
        let cursor = lastSeq
        task = Task { [weak self] in
            do {
                guard self?.isCurrent(request) == true else { return }
                var ready = false
                let connection = try subscribe(cursor)
                // 无论解析失败、GET 失败还是正常 EOF，离开当前连接作用域都直接关闭生产者。
                defer { connection.cancel() }
                self?.connection = connection
                for await result in connection.events {
                    guard let self = self, self.isCurrent(request) else { return }
                    let event = try ChatConversationEvent.parse(result.get())
                    switch event {
                    case .ready(let seq, let reset):
                        guard !ready else { throw APIError.invalidResponse }
                        // ready.seq 是服务器当前水位。reset=false 时不能提前采用它，
                        // 因为接下来的历史补发可能比它小；首次订阅和 reset 则用它建立新基线。
                        guard reset || self.lastSeq != nil else { throw APIError.invalidResponse }
                        self.onResetPreviews()
                        try await self.align(request)
                        guard self.isCurrent(request) else { return }
                        if reset { self.lastSeq = seq }
                        ready = true
                        // ready 后立刻 EOF 仍可能是故障，不能在这里重置退避，否则会一直每秒重连。
                    case .turn, .delta:
                        guard ready, let previous = self.lastSeq else { throw APIError.invalidResponse }
                        if event.sequence <= previous { continue }
                        if event.sequence - previous > 1 {
                            // delta 可能被服务器主动丢弃或因发送者排除而跳号。
                            // 依任务要求仍补拉数据库；只在 GET 成功后推进游标，失败可用旧游标再连接。
                            self.onResetPreviews()
                            try await self.align(request)
                            guard self.isCurrent(request) else { return }
                        }
                        self.onEvent(event)
                        // 发布界面更新也可能同步触发离页；取消后的回调不能继续确认游标。
                        guard self.isCurrent(request) else { return }
                        self.lastSeq = event.sequence
                        // 真正消费到新事件才恢复初始退避；重复重放不能伪装成连接进展。
                        self.retryDelay = 1_000_000_000
                    }
                }
                guard let self = self, self.isCurrent(request) else { return }
                self.reconnect(request, error: APIError.network(URLError(.networkConnectionLost)))
            } catch {
                guard let self = self, self.isCurrent(request) else { return }
                if error is CancellationError { self.stop(); return }
                self.reconnect(request, error: error)
            }
        }
    }

    private func align(_ request: UUID) async throws {
        let detail = try await fetch()
        guard isCurrent(request) else { throw CancellationError() }
        guard detail.id == conversationID else { throw APIError.invalidResponse }
        onSnapshot(detail)
        onNotice(nil)
    }

    private func reconnect(_ request: UUID, error: Error) {
        // 先关闭网络生产者，再取消消费者和安排重连；消费者此时可能根本没有等待 next()。
        connection?.cancel()
        connection = nil
        task?.cancel()
        if case APIError.http(let status, _, _) = error, [400, 401, 403, 404].contains(status) {
            onNotice("会话同步已停止，请重新进入会话或检查登录状态。")
            isActive = false
            task = nil
            return
        }
        onNotice("连接已断开，正在自动恢复会话同步…")
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30_000_000_000)
        let sleep = self.sleep
        task = Task { [weak self] in
            do {
                try await sleep(delay)
                guard let self = self, self.isCurrent(request) else { return }
                self.connect(request)
            } catch {
                // 离页和后台会取消等待；不能把取消误当成新一轮断线继续重连。
            }
        }
    }

    deinit {
        connection?.cancel()
        task?.cancel()
    }
}

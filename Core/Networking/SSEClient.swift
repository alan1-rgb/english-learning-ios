import Foundation

/// 显式持有订阅的取消入口：消费者可能正在等待 GET，而不是等待下一个 SSE 事件。
/// 此时仅取消消费任务不一定触发 AsyncStream.onTermination，必须直接取消生产任务和网络连接。
struct SSEConnection {
    let events: AsyncStream<Result<SSEEvent, APIError>>
    let cancel: @Sendable () -> Void
}

/// 每次 stream 调用只建立一次连接；正常 EOF 结束流，连接错误输出一次 failure 后结束。
/// 使用 Result 让 AsyncStream 同时表达事件和错误，重连时机与游标更新完全交给调用方。
struct SSEClient {
    private let session: URLSession
    private let requestBuilder: APIRequestBuilder
    // SSE 握手也可能返回 401，必须与普通 JSON 请求共用失效通知。
    private let notificationCenter: NotificationCenter
    private let sessionContext: SessionContext
    private var expectedSessionIdentifier: UUID?

    /// 把客户端绑定到当前登录会话；重复绑定保留原代次，避免旧页面借用新账号发送请求。
    func scopedToCurrentSession() -> SSEClient {
        var scoped = self
        if scoped.expectedSessionIdentifier == nil {
            scoped.expectedSessionIdentifier = sessionContext.identifier
        }
        return scoped
    }

    /// 会话代次只在本地比较；不一致时按取消处理，不向界面交付旧账号的数据或错误。
    private func checkSession(_ identifier: UUID) throws {
        try Task.checkCancellation()
        guard identifier == sessionContext.identifier else { throw CancellationError() }
    }

    init(
        tokenStore: any TokenStore,
        session: URLSession = APISession.shared,
        baseURL: URL? = Config.apiBaseURL,
        notificationCenter: NotificationCenter = .default,
        sessionContext: SessionContext = .shared,
        // 从 APIClient 派生时传入原代次，不能在换账号后重新绑定成新会话。
        expectedSessionIdentifier: UUID? = nil
    ) {
        self.expectedSessionIdentifier = expectedSessionIdentifier
        self.notificationCenter = notificationCenter
        self.sessionContext = sessionContext
        self.session = session
        self.requestBuilder = APIRequestBuilder(baseURL: baseURL, tokenStore: tokenStore)
    }

    func stream(
        path: String,
        method: HTTPMethod = .get,
        queryItems: [URLQueryItem] = [],
        lastSeq: String? = nil,
        // POST 的 JSON 由调用方编码为 Data；请求构造器负责添加 Content-Type 和幂等请求头。
        body: Data? = nil,
        idempotencyKey: UUID? = nil,
        // 聊天页面标识只用于服务端排除本端正文增量；UUID 不含换行，也不是鉴权凭据。
        conversationClientID: UUID? = nil
    ) -> AsyncStream<Result<SSEEvent, APIError>> {
        connection(path: path, method: method, queryItems: queryItems, lastSeq: lastSeq,
                   body: body, idempotencyKey: idempotencyKey, conversationClientID: conversationClientID).events
    }

    /// 长期订阅使用可显式取消的连接；原有仅消费事件的调用仍可使用 stream。
    func connection(
        path: String, method: HTTPMethod = .get, queryItems: [URLQueryItem] = [], lastSeq: String? = nil,
        body: Data? = nil, idempotencyKey: UUID? = nil, conversationClientID: UUID? = nil,
        // AI 详解首段可能等待约 30 秒；调用方可放宽等待，其他 SSE 仍保持原来的默认值。
        timeout: TimeInterval = 30
    ) -> SSEConnection {
        // 在调用时固定本次流的归属，避免后台任务尚未执行就发生换账号；已绑定客户端优先使用旧代次。
        let sessionIdentifier = expectedSessionIdentifier ?? sessionContext.identifier
        // 默认无界缓冲避免悄悄丢事件；调用方应及时消费，并在离开页面时取消消费任务。
        // AsyncStream 的构造闭包同步执行，因此返回连接前 cancel 一定已绑定真实 worker。
        var cancel: @Sendable () -> Void = {}
        let events = AsyncStream<Result<SSEEvent, APIError>> { continuation in
            let worker = Task {
                defer { continuation.finish() }
                do {
                    try checkSession(sessionIdentifier)
                    var items = queryItems
                    if let lastSeq = lastSeq {
                        // 显式游标优先，防止 URL 中出现多个 lastSeq；值交给 URLComponents 编码。
                        items.removeAll { $0.name == "lastSeq" }
                        items.append(URLQueryItem(name: "lastSeq", value: lastSeq))
                    }
                    var request = try await requestBuilder.makeRequest(
                        path: path, method: method, queryItems: items, body: body,
                        accept: "text/event-stream", idempotencyKey: idempotencyKey
                    )
                    request.timeoutInterval = timeout
                    if let conversationClientID = conversationClientID {
                        request.setValue(conversationClientID.uuidString, forHTTPHeaderField: "X-Conversation-Client-Id")
                    }
                    // 读取 token 会挂起任务；恢复后再次检查，防止携带下一账号的 token 发出旧请求。
                    try checkSession(sessionIdentifier)
                    let (bytes, response) = try await session.bytes(for: request)
                    // 无论正常结束、协议不符还是提前返回，都释放这一个连接，不影响注入 session 的其他请求。
                    defer { bytes.task.cancel() }
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw APIError.invalidResponse
                    }
                    // 收到响应头就报告 401，不等待错误体结束，以免长连接延迟退出登录。
                    AuthenticationEvents.reportIfUnauthorized(
                        response, request: request, sessionIdentifier: sessionIdentifier, center: notificationCenter
                    )
                    // 401 通知仍携带请求原代次；响应内容则只能交给仍属于该代次的调用方。
                    try checkSession(sessionIdentifier)
                    if !(200..<300).contains(httpResponse.statusCode) {
                        // 错误响应通常是短 JSON；限制读取量，避免把大错误页面无限积累在内存。
                        var body = Data()
                        do {
                            for try await byte in bytes {
                                // 错误体也可能是长连接；换账号后停止读取，避免旧错误进入新界面。
                                try checkSession(sessionIdentifier)
                                body.append(byte)
                                if body.count >= 65_536 { break }
                            }
                        } catch {
                            // 已收到的 HTTP 状态比读取错误体时的断线更有用；取消仍交给外层处理。
                            try checkSession(sessionIdentifier)
                        }
                        // EOF 或达到错误体上限后仍检查归属，不能把迟到的 HTTP 错误交给下一账号。
                        try checkSession(sessionIdentifier)
                        try APIResponseValidator.validate(httpResponse, data: body)
                    }
                    guard httpResponse.mimeType?.lowercased() == "text/event-stream" else {
                        throw APIError.invalidResponse
                    }
                    var parser = SSEParser()
                    for try await byte in bytes {
                        try checkSession(sessionIdentifier)
                        if let event = parser.consume(byte) {
                            // 完整事件交付前再检查一次，避免解析期间发生会话切换。
                            try checkSession(sessionIdentifier)
                            if case .terminated = continuation.yield(.success(event)) {
                                return
                            }
                        }
                    }
                    // EOF 也可能晚于退出登录；检查后直接结束，不派发残缺事件，也不重连。
                    try checkSession(sessionIdentifier)
                } catch {
                    // 断线可能直接跳过循环中的检查；旧会话的迟到网络错误同样需要静默丢弃。
                    if Task.isCancelled || error is CancellationError || sessionIdentifier != sessionContext.identifier {
                        return
                    }
                    let failure = (error as? APIError) ?? APIError.network(error)
                    continuation.yield(.failure(failure))
                }
            }
            // finish 唤醒等待 next() 的消费者；worker.cancel 同时中止仍在接收字节的 URLSession。
            // 两者都可重复调用，显式 stop、异常 defer 和 onTermination 同时发生也没有副作用。
            cancel = {
                worker.cancel()
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in worker.cancel() }
        }
        return SSEConnection(events: events, cancel: cancel)
    }
}

import Foundation

/// 每次 stream 调用只建立一次连接；正常 EOF 结束流，连接错误输出一次 failure 后结束。
/// 使用 Result 让 AsyncStream 同时表达事件和错误，重连时机与游标更新完全交给调用方。
struct SSEClient {
    private let session: URLSession
    private let requestBuilder: APIRequestBuilder
    // SSE 握手也可能返回 401，必须与普通 JSON 请求共用失效通知。
    private let notificationCenter: NotificationCenter
    private let sessionContext: SessionContext

    init(
        tokenStore: any TokenStore,
        session: URLSession = APISession.shared,
        baseURL: URL? = Config.apiBaseURL,
        notificationCenter: NotificationCenter = .default,
        sessionContext: SessionContext = .shared
    ) {
        self.notificationCenter = notificationCenter
        self.sessionContext = sessionContext
        self.session = session
        self.requestBuilder = APIRequestBuilder(baseURL: baseURL, tokenStore: tokenStore)
    }

    func stream(
        path: String,
        queryItems: [URLQueryItem] = [],
        lastSeq: String? = nil
    ) -> AsyncStream<Result<SSEEvent, APIError>> {
        // 默认无界缓冲避免悄悄丢事件；调用方应及时消费，并在离开页面时取消消费任务。
        AsyncStream { continuation in
            let worker = Task {
                defer { continuation.finish() }
                do {
                    var items = queryItems
                    if let lastSeq = lastSeq {
                        // 显式游标优先，防止 URL 中出现多个 lastSeq；值交给 URLComponents 编码。
                        items.removeAll { $0.name == "lastSeq" }
                        items.append(URLQueryItem(name: "lastSeq", value: lastSeq))
                    }
                    // 与 JSON 请求一样记录所属会话，不把本地代次发给服务器。
                    let sessionIdentifier = sessionContext.identifier
                    let request = try await requestBuilder.makeRequest(
                        path: path, method: .get, queryItems: items, accept: "text/event-stream"
                    )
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
                    if !(200..<300).contains(httpResponse.statusCode) {
                        // 错误响应通常是短 JSON；限制读取量，避免把大错误页面无限积累在内存。
                        var body = Data()
                        do {
                            for try await byte in bytes {
                                body.append(byte)
                                if body.count >= 65_536 { break }
                            }
                        } catch {
                            // 已收到的 HTTP 状态比读取错误体时的断线更有用；取消仍交给外层处理。
                            try Task.checkCancellation()
                        }
                        try APIResponseValidator.validate(httpResponse, data: body)
                    }
                    guard httpResponse.mimeType?.lowercased() == "text/event-stream" else {
                        throw APIError.invalidResponse
                    }
                    var parser = SSEParser()
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        if let event = parser.consume(byte) {
                            if case .terminated = continuation.yield(.success(event)) {
                                return
                            }
                        }
                    }
                    // 不在 EOF 时派发残缺事件，也不发起下一次连接。
                } catch {
                    if Task.isCancelled || error is CancellationError {
                        return
                    }
                    let failure = (error as? APIError) ?? APIError.network(error)
                    continuation.yield(.failure(failure))
                }
            }
            // 消费任务被取消或流被释放时取消生产任务，进而停止 URLSession 请求。
            // 只 break 循环而长期保留流并不保证取消；调用方应显式取消持有的消费 Task。
            continuation.onTermination = { @Sendable _ in
                worker.cancel()
            }
        }
    }
}

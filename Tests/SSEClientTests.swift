import Foundation
import XCTest
@testable import EnglishLearning

final class SSEClientTests: XCTestCase {
    func testMultipleEventsAndRequestResumeParameters() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream; charset=utf-8"], chunks: [Data(
                ": heartbeat\nevent: delta\ndata: first\ndata: second\n\nid: 8\nretry: 10\ndata: done\n\n".utf8
            )])
        }
        let token = UUID().uuidString
        let client = SSEClient(
            tokenStore: InMemoryTokenStore(token: token), session: harness.session, baseURL: harness.baseURL
        )
        let cursor = "8+next&中文"
        let events = try await collect(client.stream(
            path: "events",
            queryItems: [URLQueryItem(name: "room", value: "study"), URLQueryItem(name: "lastSeq", value: "old")],
            lastSeq: cursor
        ))

        XCTAssertEqual(events, [SSEEvent(event: "delta", data: "first\nsecond"), SSEEvent(event: "message", data: "done")])
        XCTAssertEqual(harness.requests.count, 1)
        let request = try XCTUnwrap(harness.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.timeoutInterval, 30)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        // 默认参数必须保留原 GET 语义，不能因为新增 POST 支持而附带 JSON 正文或幂等键。
        XCTAssertNil(request.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.httpBodyStream)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/api/v1/events")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [
            URLQueryItem(name: "room", value: "study"), URLQueryItem(name: "lastSeq", value: cursor)
        ])
    }

    func testSplitLinesAndUTF8CharactersAcrossNetworkChunks() async throws {
        // 每个字节单独 didLoad：覆盖字段名、半行、三字节中文字符和 CRLF 都被拆开的情况。
        let source = "\u{FEFF}event: delta\r\ndata: 你好\r\ndata: world\r\n\r\ndata: next\r\n\r\n"
        let chunks = source.utf8.map { Data([$0]) }
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: chunks)
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let events = try await collect(client.stream(path: "events"))
        XCTAssertEqual(events, [SSEEvent(event: "delta", data: "你好\nworld"), SSEEvent(event: "message", data: "next")])
        let request = try XCTUnwrap(harness.requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let url = try XCTUnwrap(request.url)
        XCTAssertNil(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    }

    func testCRSeparatorsEmptyDataAndSpaces() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(
                "event: ignored\r\rdata:\r\revent:\rdata:  keep: spaces \r\rdata\r\r".utf8
            )])
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let events = try await collect(client.stream(path: "events"))
        XCTAssertEqual(events, [
            SSEEvent(event: "message", data: ""),
            SSEEvent(event: "message", data: " keep: spaces "),
            SSEEvent(event: "message", data: "")
        ])
    }

    func testEOFDiscardsUnterminatedEventWithoutReconnect() async throws {
        // 第二条消息虽然有完整 data 行，但缺少事件结束空行；第三段则连一行都未收全。
        for suffix in ["data: unfinished\n", "data: half"] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(
                    ("data: complete\n\n" + suffix).utf8
                )])
            }
            let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
            let events = try await collect(client.stream(path: "events"))
            XCTAssertEqual(events, [SSEEvent(event: "message", data: "complete")])
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testHTTPFailuresAreStreamFailuresWithoutReconnect() async throws {
        for status in [401, 500] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(statusCode: status, chunks: [Data(#"{"code":"DENIED","message":"请求失败"}"#.utf8)])
            }
            let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
            var failures = 0
            for await result in client.stream(path: "events") {
                switch result {
                case .success:
                    XCTFail("HTTP 错误不应输出 SSE 事件")
                case .failure(.http(let statusCode, let code, let message)):
                    failures += 1
                    XCTAssertEqual(statusCode, status)
                    XCTAssertEqual(code, "DENIED")
                    XCTAssertEqual(message, "请求失败")
                case .failure(let error):
                    XCTFail("错误分类不正确：\(error)")
                }
            }
            XCTAssertEqual(failures, 1)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testConnectionFailureEndsStreamWithoutReconnect() async throws {
        let harness = try NetworkTestHarness { _ in
            // 握手后立即断线；可以与握手前失败复用同一套 APIError.network 分类。
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], error: URLError(.networkConnectionLost))
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        var failures = 0
        for await result in client.stream(path: "events") {
            switch result {
            case .failure(.network(let underlying)):
                failures += 1
                XCTAssertEqual((underlying as? URLError)?.code, .networkConnectionLost)
            default:
                XCTFail("断线应输出网络错误")
            }
        }
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testUnexpectedContentTypeIsRejected() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"ok":true}"#.utf8)])
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        var failures = 0
        for await result in client.stream(path: "events") {
            if case .failure(.invalidResponse) = result {
                failures += 1
            } else {
                XCTFail("非 SSE 响应不应被当作事件流")
            }
        }
        XCTAssertEqual(failures, 1)
    }

    func testCancellingConsumerStopsUnderlyingConnection() async throws {
        let received = expectation(description: "已收到首条事件")
        let stopped = expectation(description: "URLProtocol 收到取消")
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data("data: ready\n\n".utf8)],
                keepsConnectionOpen: true,
                onStop: { stopped.fulfill() }
            )
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let consumer = Task {
            for await result in client.stream(path: "events") {
                switch result {
                case .success(let event):
                    XCTAssertEqual(event.data, "ready")
                    received.fulfill()
                case .failure(let error):
                    XCTFail("主动取消不应输出业务失败：\(error)")
                }
            }
        }
        defer { consumer.cancel() }
        // 用 XCTest 的异步等待释放执行线程，不通过 sleep 猜测 URLSession 的处理时序。
        await fulfillment(of: [received], timeout: 3)
        consumer.cancel()
        await fulfillment(of: [stopped], timeout: 3)
        await consumer.value
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testParserDoesNotEmitBeforeEventDelimiter() {
        // 单独断言状态机时序，防止 URLSession 合并相邻数据块后掩盖“提前派发”的缺陷。
        var parser = SSEParser()
        for byte in "event: delta\ndata: half".utf8 {
            XCTAssertNil(parser.consume(byte))
        }
        for byte in " line\n".utf8 {
            XCTAssertNil(parser.consume(byte))
        }
        XCTAssertEqual(parser.consume(0x0A), SSEEvent(event: "delta", data: "half line"))
    }

    func testCombiningMarksAfterProtocolSeparatorsArePreserved() async throws {
        // 组合重音符会与前面的冒号或空格形成 Swift 字形簇，协议解析仍应按 ASCII 字节分隔。
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(
                "data:\u{0301}\n\ndata: \u{0301}\n\n".utf8
            )])
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let events = try await collect(client.stream(path: "events"))
        XCTAssertEqual(events, [SSEEvent(event: "message", data: "\u{0301}"), SSEEvent(event: "message", data: "\u{0301}")])
    }

    func testPOSTJSONReusesAPIClientConfigurationAndIdempotencyKey() async throws {
        let body = Data(#"{"message":"你好","conversationId":"42"}"#.utf8)
        let key = UUID()
        let token = UUID().uuidString
        let harness = try NetworkTestHarness { request in
            // 在 URLProtocol 收到请求时读取正文，同时兼容 URLSession 将 Data 转为输入流的情况。
            XCTAssertEqual(try requestBodyData(request), body)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertEqual(request.url?.path, "/api/v1/events")
            XCTAssertEqual(request.timeoutInterval, 30)
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data("data: sent\n\n".utf8)])
        }
        let client = APIClient(
            tokenStore: InMemoryTokenStore(token: token), session: harness.session, baseURL: harness.baseURL,
            notificationCenter: NotificationCenter(), sessionContext: SessionContext()
        )
        // 业务层主动重试时复用同一个键；每次 stream 仍然只发送一次请求。
        for _ in 0..<2 {
            let events = try await collect(client.sseClient.stream(path: "events", method: .post, body: body, idempotencyKey: key))
            XCTAssertEqual(events, [SSEEvent(event: "message", data: "sent")])
        }
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testPOST401UsesInjectedNotificationCenterAndOriginalSessionIdentity() async throws {
        let center = NotificationCenter()
        let context = SessionContext()
        let identifier = context.identifier
        let token = UUID().uuidString
        let notified = expectation(description: "POST SSE 发出原会话的 401 通知")
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { note in
            let request = note.object as? UnauthorizedRequest
            XCTAssertEqual(request?.authorization, "Bearer \(token)")
            XCTAssertEqual(request?.sessionIdentifier, identifier)
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401, chunks: [Data(#"{"code":"DENIED","message":"请重新登录"}"#.utf8)])
        }
        let client = APIClient(
            tokenStore: InMemoryTokenStore(token: token), session: harness.session, baseURL: harness.baseURL,
            notificationCenter: center, sessionContext: context
        ).scopedToCurrentSession()
        var failures = 0
        for await result in client.sseClient.stream(path: "events", method: .post, body: Data("{}".utf8)) {
            if case .failure(.http(let status, let code, let message)) = result {
                failures += 1
                XCTAssertEqual(status, 401)
                XCTAssertEqual(code, "DENIED")
                XCTAssertEqual(message, "请重新登录")
            } else {
                XCTFail("401 应只输出 HTTP 错误")
            }
        }
        await fulfillment(of: [notified], timeout: 2)
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testLate401KeepsOriginalNotificationIdentityWithoutDeliveringFailure() async throws {
        let context = SessionContext()
        let originalIdentifier = context.identifier
        let center = NotificationCenter()
        let notified = expectation(description: "迟到的 401 仍标记为旧会话")
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { note in
            XCTAssertEqual((note.object as? UnauthorizedRequest)?.sessionIdentifier, originalIdentifier)
            XCTAssertNotEqual(context.identifier, originalIdentifier)
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        let harness = try NetworkTestHarness { _ in
            // 请求已经发出后、响应头到达前切换会话，模拟旧账号的 401 迟到。
            context.advance()
            return MockHTTPResponse(statusCode: 401)
        }
        let client = APIClient(
            tokenStore: InMemoryTokenStore(token: "old-token"), session: harness.session,
            baseURL: harness.baseURL, notificationCenter: center, sessionContext: context
        ).scopedToCurrentSession()
        for await _ in client.sseClient.stream(path: "events", method: .post, body: Data("{}".utf8)) {
            XCTFail("旧会话的 401 不应作为新会话的流错误交付")
        }
        await fulfillment(of: [notified], timeout: 2)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testScopedClientsCannotRebindToNextAccount() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "old-token")
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话应在读取凭据和发送请求之前结束")
            return MockHTTPResponse(statusCode: 500)
        }
        let apiClient = APIClient(
            tokenStore: store, session: harness.session, baseURL: harness.baseURL,
            notificationCenter: NotificationCenter(), sessionContext: context
        ).scopedToCurrentSession()
        let sseClient = SSEClient(
            tokenStore: store, session: harness.session, baseURL: harness.baseURL, sessionContext: context
        ).scopedToCurrentSession()
        context.advance()
        await store.setToken("new-token")
        // 派生属性和重复绑定都发生在换账号之后，确保它们不能把旧代次覆盖为新代次。
        for client in [sseClient.scopedToCurrentSession(), apiClient.sseClient.scopedToCurrentSession()] {
            for await _ in client.stream(path: "events", method: .post, body: Data("{}".utf8)) {
                XCTFail("旧会话应静默结束，既不交付事件也不交付错误")
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testSessionChangeWhileReadingTokenPreventsRequest() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("读取 token 期间换账号后不能发出请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let client = SSEClient(
            tokenStore: SSESwitchingTokenStore(context: context), session: harness.session,
            baseURL: harness.baseURL, sessionContext: context
        ).scopedToCurrentSession()
        for await _ in client.stream(path: "events") {
            XCTFail("请求构造期间换账号应静默取消")
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testUnscopedClientCanStartNewStreamForNextAccount() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "old-token")
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data("data: ready\n\n".utf8)])
        }
        let client = APIClient(
            tokenStore: store, session: harness.session, baseURL: harness.baseURL, sessionContext: context
        ).sseClient
        _ = try await collect(client.stream(path: "events"))
        context.advance()
        await store.setToken("new-token")
        let events = try await collect(client.stream(path: "events"))
        XCTAssertEqual(events, [SSEEvent(event: "message", data: "ready")])
        XCTAssertEqual(harness.requests.map { $0.value(forHTTPHeaderField: "Authorization") }, ["Bearer old-token", "Bearer new-token"])
    }

    func testSessionChangeDuringStreamDiscardsLateEventsEOFAndErrors() async throws {
        // 先真正消费首条事件，再换账号并释放后续数据，避免网络缓冲让测试依赖任务调度速度。
        for ending in ["event", "eof", "error"] {
            let received = expectation(description: "换账号前收到首条事件：\(ending)")
            let finished = expectation(description: "换账号后流静默结束：\(ending)")
            let context = SessionContext()
            let harness = try SSEControlledHarness()
            let client = APIClient(
                tokenStore: InMemoryTokenStore(token: "old-token"), session: harness.session,
                baseURL: harness.baseURL, sessionContext: context
            ).sseClient
            let consumer = Task {
                var events: [SSEEvent] = []
                for await result in client.stream(path: "events") {
                    switch result {
                    case .success(let event):
                        events.append(event)
                        if events.count == 1 { received.fulfill() }
                    case .failure(let error):
                        XCTFail("会话换代后的迟到错误应被丢弃：\(error)")
                    }
                }
                XCTAssertEqual(events, [SSEEvent(event: "message", data: "first")])
                finished.fulfill()
            }
            defer { consumer.cancel() }
            await fulfillment(of: [received], timeout: 3)
            context.advance()
            switch ending {
            case "event":
                // 首批数据留下半条事件；换账号后补齐它，并再发送一条完整事件，两者都不能交付。
                harness.complete(data: Data(" late\n\ndata: another\n\n".utf8))
            case "error":
                harness.complete(error: URLError(.networkConnectionLost))
            default:
                harness.complete()
            }
            await fulfillment(of: [finished], timeout: 3)
            // 即使断言超时也取消任务，避免测试失败后留下一个永远等待网络数据的消费者。
            consumer.cancel()
            await consumer.value
        }
    }

    private func collect(_ stream: AsyncStream<Result<SSEEvent, APIError>>) async throws -> [SSEEvent] {
        var events: [SSEEvent] = []
        for await result in stream {
            events.append(try result.get())
        }
        return events
    }
}

/// 在读取凭据这一挂起点主动换代，确定性验证请求发送前的第二次检查，无需用 sleep 猜时序。
private struct SSESwitchingTokenStore: TokenStore {
    let context: SessionContext

    func accessToken() async -> String? {
        context.advance()
        return "new-token"
    }
}

/// 保存可手动结束的 mock 连接；每个实例使用独立 host，避免并行测试互相拿到对方的响应。
private final class SSEControlledHarness {
    let session: URLSession
    let baseURL: URL
    private let lock = NSLock()
    private var connection: SSEControlledURLProtocol?

    init() throws {
        let host = "\(UUID().uuidString.lowercased()).example.invalid"
        baseURL = try XCTUnwrap(URL(string: "https://\(host)/api/v1"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SSEControlledURLProtocol.self]
        session = URLSession(configuration: configuration)
        SSEControlledURLProtocol.register(host: host) { [weak self] connection in
            self?.attach(connection)
        }
    }

    private func attach(_ connection: SSEControlledURLProtocol) {
        lock.lock()
        defer { lock.unlock() }
        self.connection = connection
    }

    func complete(data: Data = Data(), error: Error? = nil) {
        lock.lock()
        let connection = self.connection
        lock.unlock()
        // 先释放锁再发送，避免 URLSession 回调进入测试代码时重复获取同一把锁。
        connection?.complete(data: data, error: error)
    }

    deinit {
        session.invalidateAndCancel()
        if let host = baseURL.host { SSEControlledURLProtocol.unregister(host: host) }
    }
}

/// 首条事件发送后保持连接，由测试决定何时发送剩余正文、EOF 或断线；整个过程不访问真实网络。
private final class SSEControlledURLProtocol: URLProtocol {
    private static let registryLock = NSLock()
    private static var handlers: [String: (SSEControlledURLProtocol) -> Void] = [:]
    // 同一连接的响应和取消放在串行队列上，避免测试线程与 URLSession 线程同时操作协议状态。
    private let deliveryQueue = DispatchQueue(label: "SSEClientTests.delivery")
    private var stopped = false

    static func register(host: String, handler: @escaping (SSEControlledURLProtocol) -> Void) {
        registryLock.lock()
        defer { registryLock.unlock() }
        handlers[host] = handler
    }

    static func unregister(host: String) {
        registryLock.lock()
        defer { registryLock.unlock() }
        handlers.removeValue(forKey: host)
    }

    private static func handler(for host: String) -> ((SSEControlledURLProtocol) -> Void)? {
        registryLock.lock()
        defer { registryLock.unlock() }
        return handlers[host]
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        deliveryQueue.async { [self] in
            guard !stopped else { return }
            guard let url = request.url, let handler = Self.handler(for: url.host ?? ""),
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: ["Content-Type": "text/event-stream"]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            handler(self)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("data: first\n\ndata: partial".utf8))
        }
    }

    func complete(data: Data, error: Error?) {
        deliveryQueue.async { [self] in
            guard !stopped else { return }
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            if let error = error {
                client?.urlProtocol(self, didFailWithError: error)
            } else {
                client?.urlProtocolDidFinishLoading(self)
            }
            stopped = true
        }
    }

    override func stopLoading() {
        deliveryQueue.async { [self] in stopped = true }
    }
}

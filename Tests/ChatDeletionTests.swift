import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class ChatDeletionTests: XCTestCase {
    func testDeleteUsesAuthenticatedPathAndAcceptsEmpty204() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/\(chatTestConversationId)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            // 删除成功没有 JSON 正文，必须走 APIClient 的忽略响应接口。
            return MockHTTPResponse(statusCode: 204)
        }
        try await chatTestService(harness).deleteConversation(id: chatTestConversationId)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testFailureKeepsRowsAndHistoryAndRetryClearsOnlyDeletionMessage() async throws {
        var deletes = 0
        var lists = 0
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "DELETE" {
                deletes += 1
                if deletes == 1 {
                    return try chatJSON(["code": "DELETE_FAILED", "message": "暂时无法删除"], statusCode: 503)
                }
                return MockHTTPResponse(statusCode: 204)
            }
            lists += 1
            if lists == 2 { return MockHTTPResponse(statusCode: 500) }
            return try chatJSON([chatSummaryFixture()])
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.refreshConversations()
        let history = model.history(id: chatTestConversationId)
        history.draft = "保留这份草稿"
        await model.refreshConversations()
        let listError = model.errorMessage
        XCTAssertNotNil(listError)

        await model.deleteConversation(id: chatTestConversationId)
        XCTAssertEqual(model.conversations.map(\.id), [chatTestConversationId])
        XCTAssertTrue(model.history(id: chatTestConversationId) === history)
        XCTAssertEqual(history.draft, "保留这份草稿")
        XCTAssertEqual(model.deletionMessage, "暂时无法删除")
        XCTAssertEqual(model.errorMessage, listError)
        XCTAssertTrue(model.deletingIDs.isEmpty)

        await model.deleteConversation(id: chatTestConversationId)
        XCTAssertTrue(model.conversations.isEmpty)
        XCTAssertNil(model.deletionMessage)
        XCTAssertEqual(model.errorMessage, listError, "删除重试不能清空独立的列表加载错误")
        XCTAssertTrue(model.deletingIDs.isEmpty)
        XCTAssertFalse(model.history(id: chatTestConversationId) === history)
        XCTAssertEqual(deletes, 2)
    }

    func testPendingDeleteBlocksDuplicatesAndPreservesRowThroughRefreshAndDeleteFailure() async throws {
        let gate = ChatDeletionResponseGate(
            started: expectation(description: "DELETE 已发出但尚未返回"),
            response: MockHTTPResponse(statusCode: 503)
        )
        defer { gate.release() }
        var lists = 0
        let harness = try ChatDeletionHarness { request in
            if request.httpMethod == "DELETE" { return .held(gate) }
            lists += 1
            return .immediate(try chatJSON(lists == 1 ? [chatSummaryFixture()] : []))
        }
        let model = ChatListModel(service: harness.service)
        await model.refreshConversations()
        let history = model.history(id: chatTestConversationId)
        let deletion = Task { await model.deleteConversation(id: chatTestConversationId) }
        defer { deletion.cancel() }
        await fulfillment(of: [gate.started], timeout: 2)
        XCTAssertEqual(model.deletingIDs, Set([chatTestConversationId]))
        XCTAssertTrue(model.history(id: chatTestConversationId) === history)

        await model.deleteConversation(id: chatTestConversationId)
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "DELETE" }.count, 1)
        // GET 已经看不到该会话，但 DELETE 还没有确认成功，此时必须保留本地行。
        await model.refreshConversations()
        XCTAssertEqual(model.conversations.map(\.id), [chatTestConversationId])
        gate.release()
        await deletion.value
        XCTAssertEqual(model.conversations.map(\.id), [chatTestConversationId])
        XCTAssertTrue(model.history(id: chatTestConversationId) === history)
        XCTAssertNotNil(model.deletionMessage)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.deletingIDs.isEmpty)
    }

    func testLateListCannotResurrectSuccessfulDeletionOrDiscardOtherRows() async throws {
        let otherID = "bb419d46-d8e9-4c48-ab76-623d72574de8"
        let gate = ChatDeletionResponseGate(
            started: expectation(description: "包含旧会话的 GET 暂扣"),
            response: try chatJSON([chatSummaryFixture(), chatSummaryFixture(id: otherID)])
        )
        defer { gate.release() }
        var lists = 0
        let harness = try ChatDeletionHarness { request in
            if request.httpMethod == "DELETE" { return .immediate(MockHTTPResponse(statusCode: 204)) }
            lists += 1
            if lists == 2 { return .held(gate) }
            return .immediate(try chatJSON([chatSummaryFixture()]))
        }
        let model = ChatListModel(service: harness.service)
        await model.refreshConversations()
        let refresh = Task { await model.refreshConversations() }
        defer { refresh.cancel() }
        await fulfillment(of: [gate.started], timeout: 2)
        await model.deleteConversation(id: chatTestConversationId)
        XCTAssertTrue(model.conversations.isEmpty)
        gate.release()
        await refresh.value
        XCTAssertEqual(model.conversations.map(\.id), [otherID], "旧快照的新行仍应加载，已删除 ID 必须过滤")
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.deletionMessage)
        // 即使后续 GET 仍带有缓存旧数据，删除标记也不能提前清除。
        await model.refreshConversations()
        XCTAssertTrue(model.conversations.isEmpty)
    }

    func testLateMissingListKeepsFailedDeletionForEitherRequestOrder() async throws {
        // 两种顺序都覆盖：GET 先发出，或者 DELETE 先发出；失败后才放行缺失该行的 GET。
        for deleteStartsFirst in [false, true] {
            let listGate = ChatDeletionResponseGate(
                started: expectation(description: "缺少删除行的 GET 暂扣"),
                response: try chatJSON([] as [[String: Any]])
            )
            let deleteGate = ChatDeletionResponseGate(
                started: expectation(description: "失败 DELETE 暂扣"),
                response: MockHTTPResponse(statusCode: 500)
            )
            defer { listGate.release(); deleteGate.release() }
            var lists = 0
            let harness = try ChatDeletionHarness { request in
                if request.httpMethod == "DELETE" { return .held(deleteGate) }
                lists += 1
                return lists == 1 ? .immediate(try chatJSON([chatSummaryFixture()])) : .held(listGate)
            }
            let model = ChatListModel(service: harness.service)
            await model.refreshConversations()
            let first = Task {
                if deleteStartsFirst { await model.deleteConversation(id: chatTestConversationId) }
                else { await model.refreshConversations() }
            }
            defer { first.cancel() }
            await fulfillment(of: [deleteStartsFirst ? deleteGate.started : listGate.started], timeout: 2)
            let second = Task {
                if deleteStartsFirst { await model.refreshConversations() }
                else { await model.deleteConversation(id: chatTestConversationId) }
            }
            defer { second.cancel() }
            await fulfillment(of: [deleteStartsFirst ? listGate.started : deleteGate.started], timeout: 2)
            deleteGate.release()
            if deleteStartsFirst { await first.value } else { await second.value }
            XCTAssertTrue(model.deletingIDs.isEmpty)
            XCTAssertNotNil(model.deletionMessage)
            listGate.release()
            if deleteStartsFirst { await second.value } else { await first.value }
            XCTAssertEqual(model.conversations.map(\.id), [chatTestConversationId])
            XCTAssertNil(model.errorMessage)
        }
    }

    func testSuccessDeactivatesCachedHistoryAndRejectsItsLateDetail() async throws {
        let detailGate = ChatDeletionResponseGate(
            started: expectation(description: "历史详情读取暂扣"),
            response: try chatJSON(chatDetailFixture())
        )
        defer { detailGate.release() }
        let harness = try ChatDeletionHarness { request in
            if request.httpMethod == "DELETE" { return .immediate(MockHTTPResponse(statusCode: 204)) }
            if request.url?.path.hasSuffix(chatTestConversationId) == true { return .held(detailGate) }
            return .immediate(try chatJSON([chatSummaryFixture()]))
        }
        let model = ChatListModel(service: harness.service)
        await model.refreshConversations()
        let history = model.history(id: chatTestConversationId)
        let loading = Task { await history.load() }
        defer { loading.cancel() }
        await fulfillment(of: [detailGate.started], timeout: 2)
        XCTAssertTrue(history.isLoading)
        await model.deleteConversation(id: chatTestConversationId)
        XCTAssertTrue(model.conversations.isEmpty)
        XCTAssertFalse(history.isLoading, "deactivate 应立即清理历史的加载状态")
        XCTAssertFalse(model.history(id: chatTestConversationId) === history)
        detailGate.release()
        await loading.value
        XCTAssertNil(history.conversation, "停用后，已删除会话的迟到详情不能继续写入旧模型")
    }
}

// 现有 MockURLProtocol 同步执行 handler；用 semaphore 卡住 handler 会同时挡住其他请求。
// 这里让 startLoading 立即返回，再由测试主动放行响应，从而真实覆盖 GET 与 DELETE 并发。
private enum ChatDeletionReply {
    case immediate(MockHTTPResponse)
    case held(ChatDeletionResponseGate)
}

private final class ChatDeletionResponseGate {
    let started: XCTestExpectation
    private let response: MockHTTPResponse
    private let lock = NSLock()
    private var completion: ((MockHTTPResponse) -> Void)?
    private var released = false

    init(started: XCTestExpectation, response: MockHTTPResponse) {
        self.started = started
        self.response = response
    }

    func hold(_ callback: @escaping (MockHTTPResponse) -> Void) {
        lock.lock()
        let alreadyReleased = released
        if !alreadyReleased { completion = callback }
        lock.unlock()
        started.fulfill()
        if alreadyReleased { callback(response) }
    }

    func release() {
        lock.lock()
        released = true
        let callback = completion
        completion = nil
        lock.unlock()
        // 回调在锁外执行，重复 release 也不会把一个 HTTP 响应发送两次。
        callback?(response)
    }
}

private final class ChatDeletionURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) throws -> ChatDeletionReply
    private static let registryLock = NSLock()
    private static var handlers: [String: Handler] = [:]
    private let stateLock = NSRecursiveLock()
    private var stopped = false

    static func register(host: String, handler: Handler?) {
        registryLock.lock()
        handlers[host] = handler
        registryLock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.registryLock.lock()
        let handler = Self.handlers[request.url?.host ?? ""]
        Self.registryLock.unlock()
        do {
            guard let handler = handler else { throw URLError(.unsupportedURL) }
            switch try handler(request) {
            case .immediate(let response): respond(response)
            case .held(let gate): gate.hold { [weak self] response in self?.respond(response) }
            }
        } catch {
            respond(MockHTTPResponse(error: error))
        }
    }

    private func respond(_ stub: MockHTTPResponse) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !stopped, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: stub.statusCode,
                                             httpVersion: "HTTP/1.1", headerFields: stub.headers) else { return }
        stopped = true
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks { client?.urlProtocol(self, didLoad: chunk) }
        if let error = stub.error { client?.urlProtocol(self, didFailWithError: error) }
        else { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() {
        // URLSession 取消后不能再发送门闩中保留的响应；锁保护取消与放行之间的竞争。
        stateLock.lock()
        stopped = true
        stateLock.unlock()
    }
}

private final class ChatDeletionHarness {
    let service: ChatService
    private let session: URLSession
    private let host: String
    private let requestsLock = NSLock()
    private var recordedRequests: [URLRequest] = []

    init(handler: @escaping ChatDeletionURLProtocol.Handler) throws {
        host = "\(UUID().uuidString.lowercased()).example.invalid"
        let baseURL = try XCTUnwrap(URL(string: "https://\(host)"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChatDeletionURLProtocol.self]
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
        service = ChatService(client: APIClient(
            tokenStore: InMemoryTokenStore(token: "chat-test-token"), session: session,
            baseURL: baseURL, notificationCenter: NotificationCenter(), sessionContext: SessionContext()
        ))
        // 每个测试使用独立 host 和记录锁，避免并行执行时覆盖其他测试的响应。
        ChatDeletionURLProtocol.register(host: host) { [weak self] request in
            self?.record(request)
            return try handler(request)
        }
    }

    var requests: [URLRequest] {
        requestsLock.lock()
        defer { requestsLock.unlock() }
        return recordedRequests
    }

    private func record(_ request: URLRequest) {
        requestsLock.lock()
        recordedRequests.append(request)
        requestsLock.unlock()
    }

    deinit {
        session.invalidateAndCancel()
        ChatDeletionURLProtocol.register(host: host, handler: nil)
    }
}

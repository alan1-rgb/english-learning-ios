import Foundation
import XCTest
@testable import EnglishLearning

/// 验证客户端确实发出通知，避免仅测试 AuthSession 的处理函数而遗漏网络层接线。
final class AuthenticationEventsTests: XCTestCase {
    private struct Payload: Decodable { let value: Int }

    func testJSON401ReportsRequestIdentityBeforeThrowing() async throws {
        let token = UUID().uuidString
        let center = NotificationCenter()
        let context = SessionContext()
        let expectedIdentifier = context.identifier
        let notified = expectation(description: "收到 JSON 401 通知")
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { note in
            let request = note.object as? UnauthorizedRequest
            XCTAssertEqual(request?.authorization, "Bearer \(token)")
            XCTAssertEqual(request?.sessionIdentifier, expectedIdentifier)
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        // HTML 错误页不应阻止通知或改变 HTTP 错误类型。
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401, chunks: [Data("<h1>Unauthorized</h1>".utf8)])
        }
        let client = APIClient(
            tokenStore: InMemoryTokenStore(token: token), session: harness.session,
            baseURL: harness.baseURL, notificationCenter: center, sessionContext: context
        )
        do {
            let _: Payload = try await client.send(path: "profile")
            XCTFail("401 应抛出 HTTP 错误")
        } catch APIError.http(let status, _, _) {
            XCTAssertEqual(status, 401)
        }
        await fulfillment(of: [notified], timeout: 2)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testJSON401NotifiesBeforeUnfinishedErrorBody() async throws {
        let center = NotificationCenter()
        let notified = expectation(description: "JSON 错误体未结束时已通知 401")
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { _ in
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401, keepsConnectionOpen: true)
        }
        let client = APIClient(
            tokenStore: InMemoryTokenStore(), session: harness.session,
            baseURL: harness.baseURL, notificationCenter: center
        )
        let task = Task {
            let _: Payload = try await client.send(path: "profile")
        }
        await fulfillment(of: [notified], timeout: 2)
        task.cancel()
        do {
            try await task.value
            XCTFail("取消应结束请求")
        } catch is CancellationError { }
    }

    func testJSON401WithInterruptedBodyStillReportsHTTPError() async throws {
        let center = NotificationCenter()
        let notified = expectation(description: "断流的 401 仍发出通知")
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { _ in
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401, error: URLError(.networkConnectionLost))
        }
        let client = APIClient(
            tokenStore: InMemoryTokenStore(), session: harness.session,
            baseURL: harness.baseURL, notificationCenter: center
        )
        do {
            let _: Payload = try await client.send(path: "profile")
            XCTFail("断流的 401 也应该抛错")
        } catch APIError.http(let status, _, _) {
            XCTAssertEqual(status, 401)
        }
        await fulfillment(of: [notified], timeout: 2)
    }

    func testDefaultSessionDoesNotPersistCookiesOrResponses() {
        // 读取配置本身，不访问网络；防止未来改回 shared session 使登录响应经缓存落盘。
        let configuration = APISession.shared.configuration
        XCTAssertNil(configuration.urlCache)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertFalse(configuration.httpShouldSetCookies)
    }

    func testNon401ResponsesDoNotSendUnauthorizedNotification() async throws {
        let center = NotificationCenter()
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { _ in
            XCTFail("成功、403 和 500 都不能清除会话")
        }
        defer { center.removeObserver(observer) }
        for status in [200, 403, 500] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(statusCode: status, chunks: [Data(#"{"value":1}"#.utf8)])
            }
            let client = APIClient(
                tokenStore: InMemoryTokenStore(), session: harness.session,
                baseURL: harness.baseURL, notificationCenter: center
            )
            do {
                let _: Payload = try await client.send(path: "profile")
                XCTAssertEqual(status, 200)
            } catch APIError.http(let actual, _, _) {
                XCTAssertEqual(actual, status)
            }
        }
    }

    func testSSE401NotifiesBeforeUnfinishedErrorBody() async throws {
        let token = UUID().uuidString
        let center = NotificationCenter()
        let notified = expectation(description: "收到 SSE 401 通知，不等待错误体 EOF")
        let disconnected = expectation(description: "取消后释放 SSE 连接")
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { note in
            XCTAssertEqual((note.object as? UnauthorizedRequest)?.authorization, "Bearer \(token)")
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401, keepsConnectionOpen: true, onStop: { disconnected.fulfill() })
        }
        let client = SSEClient(
            tokenStore: InMemoryTokenStore(token: token), session: harness.session,
            baseURL: harness.baseURL, notificationCenter: center
        )
        let stream = client.stream(path: "events")
        let consumer = Task {
            for await _ in stream { }
        }
        await fulfillment(of: [notified], timeout: 2)
        consumer.cancel()
        await consumer.value
        await fulfillment(of: [disconnected], timeout: 2)
        XCTAssertEqual(harness.requests.count, 1)
    }

    @MainActor
    func testBusiness401NotificationDrivesSessionCleanup() async throws {
        let center = NotificationCenter()
        let context = SessionContext()
        let store = InMemoryTokenStore(token: UUID().uuidString)
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 401) }
        let client = APIClient(
            tokenStore: store, session: harness.session, baseURL: harness.baseURL,
            notificationCenter: center, sessionContext: context
        )
        let session = AuthSession(tokenStore: store, service: AuthService(client: client), sessionContext: context)
        await session.restore()
        let cleared = expectation(description: "通知驱动会话清理完成")
        // 模拟 App 层的监听与 MainActor 切换，串起客户端、通知、会话和存储四个环节。
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { note in
            guard let request = note.object as? UnauthorizedRequest else {
                XCTFail("通知缺少请求身份")
                return
            }
            Task { @MainActor in
                await session.handleUnauthorized(request)
                cleared.fulfill()
            }
        }
        defer { center.removeObserver(observer) }
        do {
            let _: Payload = try await client.send(path: "profile")
            XCTFail("业务接口应返回 401")
        } catch APIError.http(let status, _, _) {
            XCTAssertEqual(status, 401)
        }
        await fulfillment(of: [cleared], timeout: 2)
        XCTAssertEqual(session.phase, .signedOut)
        let deleted = await store.accessToken()
        XCTAssertNil(deleted)
    }

    func testEmpty204LogoutResponseNeedsNoJSON() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 204) }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        try await client.sendIgnoringResponse(path: "auth/token-logout", method: .post)
        XCTAssertEqual(harness.requests.count, 1)
    }
}

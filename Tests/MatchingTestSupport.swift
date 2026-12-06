import Foundation
import XCTest
@testable import EnglishLearning

/// 每个测试都创建独立的 mock host，业务请求仍经过真实 APIClient，不访问线上接口。
func matchingTestClient(
    _ harness: NetworkTestHarness,
    context: SessionContext = SessionContext(),
    store: InMemoryTokenStore = InMemoryTokenStore(token: "matching-test-token")
) -> APIClient {
    APIClient(
        tokenStore: store, session: harness.session,
        baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
        notificationCenter: NotificationCenter(), sessionContext: context
    )
}

/// 保持后端真实约定：不足 8 个时保留 availableCount，但 items 必须为空。
func matchingRoundResponse(count: Int = 10, available: Int = 10, prefix: String = "") throws -> MockHTTPResponse {
    let items = available >= 8 ? (1...available).map { index in
        ["id": "\(prefix)\(index)", "word": "word-\(index)", "meaning": "释义 \(index)"]
    } : []
    return try matchingJSON(["items": items, "requestedCount": count, "availableCount": available])
}

func matchingJSON(_ value: Any) throws -> MockHTTPResponse {
    MockHTTPResponse(headers: ["Content-Type": "application/json", "Cache-Control": "no-store, private"],
                     chunks: [try JSONSerialization.data(withJSONObject: value)])
}

func matchingItems(_ count: Int = 8) -> [MatchingItem] {
    (1...count).map { MatchingItem(id: String($0), word: "word-\($0)", meaning: "释义 \($0)") }
}

/// 单调时钟由测试手动推进，既能验证整秒边界，也不让 XCTest 为计时真实等待。
@MainActor
final class MatchingTestClock {
    var time: TimeInterval = 100
}

/// 保留对重复参数的检查，防止一次请求里出现两个 source 或两个 bookId 而被服务器误解。
func matchingQuery(_ request: URLRequest) throws -> [String: String] {
    let url = try XCTUnwrap(request.url)
    let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
    var result: [String: String] = [:]
    for item in components.queryItems ?? [] {
        XCTAssertNil(result[item.name], "查询参数不应重复")
        result[item.name] = try XCTUnwrap(item.value)
    }
    return result
}

/// 用锁保护脚本下标，让 URLProtocol 的后台回调能按顺序消费响应；额外请求直接令测试失败。
final class MatchingResponseScript {
    private let lock = NSLock()
    private let responses: [MockHTTPResponse]
    private var index = 0

    init(_ responses: [MockHTTPResponse]) { self.responses = responses }

    func handle(_ request: URLRequest) -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        guard index < responses.count else {
            XCTFail("出现预期外请求：\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return MockHTTPResponse(statusCode: 500)
        }
        defer { index += 1 }
        return responses[index]
    }
}

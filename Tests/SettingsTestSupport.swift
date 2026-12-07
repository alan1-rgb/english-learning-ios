import Foundation
import XCTest
@testable import EnglishLearning

/// 每个测试使用独立会话和 mock 地址，既经过真正的 APIClient，也不会读取真实登录凭据。
func settingsTestClient(
    _ harness: NetworkTestHarness,
    context: SessionContext = SessionContext(),
    store: any TokenStore = InMemoryTokenStore(token: "settings-test-token")
) -> APIClient {
    APIClient(
        tokenStore: store, session: harness.session,
        // harness 的地址带 /api/v1，而设置服务已经包含该路径，因此这里传服务器根地址。
        baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
        notificationCenter: NotificationCenter(), sessionContext: context
    )
}

/// 默认 ID 和版本都超过 Double 能精确表达的整数范围，帮助发现错误的浮点数中转。
func settingsUser(
    id: String = "9223372036854775806", username: String = "alice",
    timezone: String = "Asia/Shanghai", dailyNewLimit: Int = 20,
    version: Int64 = 9_007_199_254_740_993,
    pending: String? = nil, effectiveAt: String? = nil
) -> CurrentUserResponse {
    CurrentUserResponse(
        id: id, username: username, timezone: timezone, dailyNewLimit: dailyNewLimit,
        settingsVersion: version, pendingTimezone: pending, timezoneEffectiveAt: effectiveAt
    )
}

/// 从明确的服务端快照制作 JSON；NSNumber(value: Int64) 保留整数，不先转成 Double。
func settingsResponse(_ user: CurrentUserResponse = settingsUser()) throws -> MockHTTPResponse {
    var json: [String: Any] = [
        "id": user.id, "username": user.username, "timezone": user.timezone,
        "dailyNewLimit": user.dailyNewLimit, "settingsVersion": NSNumber(value: user.settingsVersion)
    ]
    if let pending = user.pendingTimezone { json["pendingTimezone"] = pending }
    if let time = user.timezoneEffectiveAt { json["timezoneEffectiveAt"] = time }
    return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
}

/// 必须在 URLProtocol handler 中调用：URLSession 可能把正文变成只能读取一次的输入流。
/// 同时检查完整键集合和强类型解码，避免多传本地偏好、把数字写成字符串或使用 snake_case。
func assertSettingsPATCH(
    _ request: URLRequest, timezone: String, version: Int64,
    token: String = "settings-test-token", file: StaticString = #filePath, line: UInt = #line
) throws {
    XCTAssertEqual(request.httpMethod, "PATCH", file: file, line: line)
    XCTAssertEqual(request.url?.path, "/api/v1/me/settings", file: file, line: line)
    XCTAssertNil(request.url?.query, file: file, line: line)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)", file: file, line: line)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json", file: file, line: line)
    let data = try requestBodyData(request)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], file: file, line: line)
    XCTAssertEqual(Set(object.keys), Set(["timezone", "expectedSettingsVersion"]), file: file, line: line)
    struct Body: Decodable {
        let timezone: String
        let expectedSettingsVersion: Int64
    }
    let body = try JSONDecoder().decode(Body.self, from: data)
    XCTAssertEqual(body.timezone, timezone, file: file, line: line)
    XCTAssertEqual(body.expectedSettingsVersion, version, file: file, line: line)
}

/// 每个请求消费一个步骤；多发、重放和顺序错误都会让测试失败，而不是悄悄返回最后一次响应。
/// handler 会在 URLSession 的线程调用，所以用锁保护序号；执行步骤前解锁，避免回调嵌套死锁。
final class SettingsRequestScript {
    private let lock = NSLock()
    private var index = 0
    private let steps: [MockURLProtocol.Handler]

    init(_ steps: [MockURLProtocol.Handler]) { self.steps = steps }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        lock.lock()
        let current = index
        index += 1
        lock.unlock()
        guard current < steps.count else {
            XCTFail("设置同步发出了脚本之外的请求：\(request.httpMethod ?? "未知")")
            throw URLError(.badServerResponse)
        }
        return try steps[current](request)
    }
}

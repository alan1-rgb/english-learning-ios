import Foundation
import XCTest
@testable import EnglishLearning

/// 只替换传输层；鉴权、路径拼接、JSON 编解码和会话检查全部经过真实客户端。
final class SettingsServiceTests: XCTestCase {
    func testCurrentUserGETUsesBearerAndPreservesLargeStringIDAndInt64Version() async throws {
        let expected = settingsUser(version: Int64.max - 1)
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/me")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer settings-test-token")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            return try settingsResponse(expected)
        }
        let user = try await SettingsService(client: settingsTestClient(harness)).currentUser()
        XCTAssertEqual(user, expected)
        XCTAssertEqual(user.id, "9223372036854775806")
        XCTAssertEqual(user.settingsVersion, 9_223_372_036_854_775_806)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testOptionalPendingAndNoticeKeepExactServerTimeWithoutLocalActivation() async throws {
        // 缺失字段与显式 null 都合法；有待生效时区但缺时间时，要显示明确的刷新提示。
        // Swift 原始字符串以 "# 结束，这个引号不属于字符串内容。
        // 所以 JSON 字符串值末尾需要写成 ""#：前一个引号闭合 JSON，后面的 "# 闭合 Swift 字面量。
        let cases: [(String, String?, String?, String?)] = [
            ("", nil, nil, nil),
            (#", "pendingTimezone": null, "timezoneEffectiveAt": null"#, nil, nil, nil),
            (#", "timezoneEffectiveAt": "2000-01-01T00:00:00Z""#, nil, "2000-01-01T00:00:00Z", nil),
            (#", "pendingTimezone": "Europe/London""#, "Europe/London", nil,
             "待生效时区：Europe/London\n生效时间（服务端）：服务端暂未返回，请刷新确认"),
            (#", "pendingTimezone": "Europe/London", "timezoneEffectiveAt": "2000-01-01T00:00:00Z""#,
             "Europe/London", "2000-01-01T00:00:00Z",
             "待生效时区：Europe/London\n生效时间（服务端）：2000-01-01T00:00:00Z"),
            (#", "pendingTimezone": "Asia/Tokyo", "timezoneEffectiveAt": "2000-01-01T09:00:00+09:00""#,
             "Asia/Tokyo", "2000-01-01T09:00:00+09:00",
             "待生效时区：Asia/Tokyo\n生效时间（服务端）：2000-01-01T09:00:00+09:00")
        ]
        for (index, entry) in cases.enumerated() {
            let (suffix, pending, time, notice) = entry
            let label = "第 \(index + 1) 组设置响应"
            let json = """
            {"id":"9223372036854775806","username":"alice","timezone":"Asia/Shanghai",
             "dailyNewLimit":20,"settingsVersion":9007199254740993\(suffix)}
            """
            let data = Data(json.utf8)
            // 先在进入 URLSession 前检查原始 JSON，夹具缺引号时能直接定位到输入数据。
            // 再用生产模型解码，独立验证可选字段和 Int64；不经过浮点数中转。
            _ = try XCTUnwrap(try? JSONSerialization.jsonObject(with: data), "\(label) 必须是合法 JSON")
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let decoded = try decoder.decode(CurrentUserResponse.self, from: data)
            XCTAssertEqual(decoded, settingsUser(pending: pending, effectiveAt: time), label)
            XCTAssertEqual(decoded.pendingNotice, notice, label)

            // 相同数据分别整块和逐字节投递，验证 bytes(for:) 会收齐正文后才解码。
            // 逐字节投递还会把字符串、数字和最后的闭合括号拆开，帮助发现丢字节或提前结束。
            for chunks in [[data], data.map { Data([$0]) }] {
                let transportLabel = "\(label)，\(chunks.count) 个数据块"
                let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: chunks) }
                let user = try await SettingsService(client: settingsTestClient(harness)).currentUser()
                XCTAssertEqual(user, decoded, "\(transportLabel)：网络读取结果应与直接解码完全一致")
                XCTAssertEqual(user.pendingTimezone, pending, transportLabel)
                XCTAssertEqual(user.timezoneEffectiveAt, time, transportLabel)
                XCTAssertEqual(user.pendingNotice, notice, "\(transportLabel)：逐字检查用户实际看见的文字")
                XCTAssertEqual(user.timezone, "Asia/Shanghai", "过去的生效时间也不能使客户端擅自切换时区")
                XCTAssertEqual(user.settingsVersion, 9_007_199_254_740_993, transportLabel)
                XCTAssertEqual(harness.requests.count, 1, "\(transportLabel)：不能重试或重复发送")
            }
        }
    }

    func testPATCHContainsExactlyTwoCamelCaseFieldsAndExactIntegerVersion() async throws {
        // 同时检查合法下界和大整数上界，防止编码过程把版本变成字符串或丢失精度。
        for version in [Int64(0), 9_007_199_254_740_993, Int64.max - 1] {
            let expected = settingsUser(version: 73, pending: "America/New_York", effectiveAt: "2030-01-02T00:00:00Z")
            let harness = try NetworkTestHarness { request in
                try assertSettingsPATCH(request, timezone: "America/New_York", version: version)
                return try settingsResponse(expected)
            }
            let response = try await SettingsService(client: settingsTestClient(harness)).updateTimezone(
                "America/New_York", expectedSettingsVersion: version
            )
            XCTAssertEqual(response, expected)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testInvalidTimezoneAndVersionNeverSendRequests() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("无效输入必须在发送前拒绝")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = SettingsService(client: settingsTestClient(harness))
        let invalid: [(String, Int64)] = [("", 0), ("UTC", -1), ("UTC", Int64.max)]
        for (timezone, version) in invalid {
            do {
                _ = try await service.updateTimezone(timezone, expectedSettingsVersion: version)
                XCTFail("不应接受无效时区或版本")
            } catch APIError.invalidRequest {
                // 这里期望的是本地参数错误，不能变成网络错误或静默成功。
            } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testServiceBoundBeforeAccountSwitchCannotGETOrPATCHWithNewToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try settingsResponse(settingsUser(id: "2", username: "bob"))
        }
        let client = settingsTestClient(harness, context: context, store: store)
        let old = SettingsService(client: client)
        context.advance()
        await store.setToken("account-b")
        for saving in [false, true] {
            do {
                if saving { _ = try await old.updateTimezone("UTC", expectedSettingsVersion: 1) }
                else { _ = try await old.currentUser() }
                XCTFail("旧服务不能借用新账号凭据")
            } catch is CancellationError {
                // 旧会话视为取消，避免继续使用旧页面里的账号资料。
            } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        let fresh = try await SettingsService(client: client).currentUser()
        XCTAssertEqual(fresh.username, "bob")
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testAccountSwitchDuringTokenReadRejectsGETAndPATCHBeforeSending() async throws {
        for saving in [false, true] {
            let context = SessionContext()
            let harness = try NetworkTestHarness { _ in
                XCTFail("读取凭据期间已经换账号，旧请求不能进入网络")
                return MockHTTPResponse(statusCode: 500)
            }
            let store = SettingsSwitchingTokenStore(context: context)
            let service = SettingsService(client: settingsTestClient(harness, context: context, store: store))
            do {
                if saving { _ = try await service.updateTimezone("UTC", expectedSettingsVersion: 1) }
                else { _ = try await service.currentUser() }
                XCTFail("会话切换后应取消请求")
            } catch is CancellationError {
                // 在 TokenStore 的异步边界制造切换，不依赖定时器碰运气。
            } catch { XCTFail("错误类型不符：\(error)") }
            XCTAssertTrue(harness.requests.isEmpty)
        }
    }
}

/// 模拟凭据尚未读取完成时用户换账号；只改变本测试注入的会话，不影响全局会话。
private struct SettingsSwitchingTokenStore: TokenStore {
    let context: SessionContext
    func accessToken() async -> String? {
        context.advance()
        return "account-b"
    }
}

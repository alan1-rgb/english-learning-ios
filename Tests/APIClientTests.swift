import Foundation
import XCTest
@testable import EnglishLearning

final class APIClientTests: XCTestCase {
    private struct Profile: Decodable, Equatable {
        let userId: Int
        let displayName: String
    }

    func testSuccessDecodesSnakeCaseAndInjectsRequestSettings() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"user_id":7,"display_name":"学习者"}"#.utf8)])
        }
        // 随机生成测试凭据，仓库中不保存任何真实或固定 token。
        let token = UUID().uuidString
        let client = APIClient(
            tokenStore: InMemoryTokenStore(token: token), session: harness.session, baseURL: harness.baseURL
        )
        let profile: Profile = try await client.send(
            path: "/profile", queryItems: [URLQueryItem(name: "q", value: "a&b 中文")]
        )

        XCTAssertEqual(profile, Profile(userId: 7, displayName: "学习者"))
        let request = try XCTUnwrap(harness.requests.first)
        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/api/v1/profile")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "q", value: "a&b 中文")])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(request.timeoutInterval, 30)
    }

    func testPostEncodesSnakeCaseJSON() async throws {
        struct Update: Encodable {
            let displayName: String
        }
        let harness = try NetworkTestHarness { request in
            let json = try JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String]
            XCTAssertEqual(json, ["display_name": "新名字"])
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            return MockHTTPResponse(chunks: [Data(#"{"user_id":7,"display_name":"新名字"}"#.utf8)])
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let profile: Profile = try await client.send(path: "profile", method: .post, body: Update(displayName: "新名字"))
        XCTAssertEqual(profile.displayName, "新名字")
        XCTAssertEqual(harness.requests.count, 1)
    }

    func test401PreservesStatusAndBusinessFieldsWithoutRetry() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401, chunks: [Data(#"{"code":"UNAUTHORIZED","message":"请登录"}"#.utf8)])
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        do {
            let _: Profile = try await client.send(path: "profile")
            XCTFail("401 应抛出 HTTP 错误")
        } catch APIError.http(let statusCode, let code, let message) {
            XCTAssertEqual(statusCode, 401)
            XCTAssertEqual(code, "UNAUTHORIZED")
            XCTAssertEqual(message, "请登录")
        }
        XCTAssertEqual(harness.requests.count, 1)
    }

    func test500PreservesNumericCodeWithoutRetry() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 500, chunks: [Data(#"{"code":50001,"message":"服务暂不可用"}"#.utf8)])
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        do {
            let _: Profile = try await client.send(path: "profile")
            XCTFail("500 应抛出 HTTP 错误")
        } catch APIError.http(let statusCode, let code, let message) {
            XCTAssertEqual(statusCode, 500)
            XCTAssertEqual(code, "50001")
            XCTAssertEqual(message, "服务暂不可用")
        }
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testNonJSONErrorStillPreservesHTTPStatus() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 500, headers: ["Content-Type": "text/html"], chunks: [Data("<h1>failure</h1>".utf8)])
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        do {
            let _: Profile = try await client.send(path: "profile")
            XCTFail("HTML 错误页也应该保留 HTTP 状态")
        } catch APIError.http(let statusCode, let code, let message) {
            XCTAssertEqual(statusCode, 500)
            XCTAssertNil(code)
            XCTAssertNil(message)
        }
    }

    func testNetworkFailurePreservesUnderlyingErrorWithoutRetry() async throws {
        let harness = try NetworkTestHarness { _ in
            throw URLError(.timedOut)
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        do {
            let _: Profile = try await client.send(path: "profile")
            XCTFail("超时应抛出网络错误")
        } catch APIError.network(let underlying) {
            XCTAssertEqual((underlying as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testMalformedSuccessBodyProducesDecodingError() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"user_id":"wrong type"}"#.utf8)])
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        do {
            let _: Profile = try await client.send(path: "profile")
            XCTFail("错误的字段类型应抛出解码错误")
        } catch APIError.decoding(let underlying) {
            XCTAssertTrue(underlying is DecodingError)
        }
    }

    func testExplicitBusinessFailureInSuccessfulHTTPResponse() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"success":false,"code":"LIMIT","message":"已达上限"}"#.utf8)])
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        do {
            let _: Profile = try await client.send(path: "profile")
            XCTFail("显式 success:false 应抛出业务错误")
        } catch APIError.business(let code, let message) {
            XCTAssertEqual(code, "LIMIT")
            XCTAssertEqual(message, "已达上限")
        }
    }

    func testTokenIsReadAgainAfterUpdateAndClear() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"user_id":7,"display_name":"学习者"}"#.utf8)])
        }
        let store = InMemoryTokenStore()
        let client = APIClient(tokenStore: store, session: harness.session, baseURL: harness.baseURL)
        let _: Profile = try await client.send(path: "profile")
        let token = UUID().uuidString
        await store.setToken(token)
        let _: Profile = try await client.send(path: "profile")
        await store.setToken(nil)
        let _: Profile = try await client.send(path: "profile")

        // 同一个客户端必须观察到 token 的最新值，登出后不再发送 Authorization。
        XCTAssertEqual(harness.requests.map { $0.value(forHTTPHeaderField: "Authorization") },
                       [nil, "Bearer \(token)", nil])
    }

    func testEncodingFailureDoesNotStartRequest() async throws {
        struct InvalidBody: Encodable { let value: Double }
        let harness = try NetworkTestHarness { _ in
            XCTFail("编码失败不应发送网络请求")
            return MockHTTPResponse()
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        do {
            // JSON 不支持无穷大，利用真实编码器验证编码错误分支。
            let _: Profile = try await client.send(path: "profile", method: .post, body: InvalidBody(value: .infinity))
            XCTFail("无穷大应导致编码失败")
        } catch APIError.encoding(let underlying) {
            XCTAssertTrue(underlying is EncodingError)
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testInvalidBaseURLDoesNotStartRequest() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("地址无效不应发送网络请求")
            return MockHTTPResponse()
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: nil)
        do {
            let _: Profile = try await client.send(path: "profile")
            XCTFail("缺失地址应抛出请求错误")
        } catch APIError.invalidRequest {
            XCTAssertTrue(harness.requests.isEmpty)
        }
    }
}

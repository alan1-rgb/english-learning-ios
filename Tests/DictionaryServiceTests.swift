import Foundation
import XCTest
@testable import EnglishLearning

/// 用真实 APIClient 与 URLProtocol 验证请求和解码，不访问部署环境或有道。
@MainActor
final class DictionaryServiceTests: XCTestCase {
    func testSearchEncodesQueryAndPreservesServerOrderCanonicalWordAndSource() async throws {
        let query = "running & + / ? 中文"
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/words")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dictionary-test-token")
            let components = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.queryItems, [URLQueryItem(name: "q", value: query), URLQueryItem(name: "query", value: query)])
            XCTAssertNil(components.fragment)
            return MockHTTPResponse(chunks: [Data(#"[{"id":"9223372036854775806","word":"run","phonetic":"rʌn","translation":"v. 跑\\nn. 奔跑","source":"ECDICT"},{"id":"8","word":"running","translation":"跑步","source":"youdao"}]"#.utf8)])
        }
        let words = try await dictionaryTestService(harness).search(query: " \(query) ")
        XCTAssertEqual(words.map(\.id), ["9223372036854775806", "8"])
        XCTAssertEqual(words.map(\.word), ["run", "running"])
        XCTAssertEqual(words[0].phonetic, "rʌn")
        XCTAssertEqual(words[0].summary, "v. 跑")
        XCTAssertEqual(words[1].sourceLabel, "有道词典")
        XCTAssertEqual(harness.requests.count, 1, "词形和有道兜底不能触发客户端二次搜索")
    }

    func testEmptyQuerySkipsNetworkAndEmptyArrayRemainsEmpty() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [Data("[]".utf8)]) }
        let service = dictionaryTestService(harness)
        let blank = try await service.search(query: " \n ")
        XCTAssertTrue(blank.isEmpty)
        XCTAssertTrue(harness.requests.isEmpty)
        let missing = try await service.search(query: "unlisted")
        XCTAssertTrue(missing.isEmpty)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testDetailUsesIDAndDecodesEveryFieldIncludingIntegerOxford() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/words/9223372036854775806")
            XCTAssertNil(request.url?.query)
            return MockHTTPResponse(chunks: [Data(dictionaryFullFixture.utf8)])
        }
        let word = try await dictionaryTestService(harness).word(id: "9223372036854775806")
        XCTAssertEqual(word.id, "9223372036854775806")
        XCTAssertEqual(word.word, "run")
        XCTAssertEqual(word.phonetic, "rʌn")
        XCTAssertEqual(word.definition, "v. move quickly\nn. an act of running")
        XCTAssertEqual(word.translation, "v. 跑\\nn. 奔跑")
        XCTAssertEqual(word.pos, "v.; n.")
        XCTAssertEqual(word.collins, 5)
        XCTAssertEqual(word.oxford, 1)
        XCTAssertEqual(word.bnc, 120)
        XCTAssertEqual(word.frq, 90)
        XCTAssertEqual(word.exchange, "p:ran/d:run/i:running/3:runs/s:runs/0:run/1:1")
        XCTAssertEqual(word.tags, "cet4 cet6")
        XCTAssertEqual(word.source, "ECDICT")
    }

    func testPronunciationDownloadsBothAccentsWithBearerAndNoTokenInURL() async throws {
        let bytes = Data([0x49, 0x44, 0x33, 0x01])
        for accent in DictionaryAccent.allCases {
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/words/7/pronunciation")
                XCTAssertEqual(request.url?.query, "accent=\(accent.rawValue)")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dictionary-test-token")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "audio/*, application/octet-stream")
                return MockHTTPResponse(headers: ["Content-Type": "audio/mpeg"], chunks: [bytes])
            }
            let url = try await dictionaryTestService(harness).pronunciation(id: "7", accent: accent)
            defer { try? FileManager.default.removeItem(at: url) }
            XCTAssertTrue(url.isFileURL)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testInvalidIDsNeverReachDetailOrPronunciationNetwork() async throws {
        let harness = try NetworkTestHarness { _ in XCTFail("非法 ID 不应发请求"); return MockHTTPResponse() }
        let service = dictionaryTestService(harness)
        for id in ["", "0", "-1", "../7", "7?q=bad", "７", "9223372036854775808"] {
            do { _ = try await service.word(id: id); XCTFail("应拒绝非法 ID") }
            catch APIError.invalidRequest { }
            do { _ = try await service.pronunciation(id: id, accent: .us); XCTFail("应拒绝非法 ID") }
            catch APIError.invalidRequest { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testOldAccountCannotSearchLoadOrDownloadUsingNewCredentials() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in XCTFail("旧账号不得请求"); return MockHTTPResponse() }
        let service = dictionaryTestService(harness, context: context)
        context.advance()
        do { _ = try await service.search(query: "word"); XCTFail("应取消旧账号搜索") }
        catch is CancellationError { }
        do { _ = try await service.word(id: "7"); XCTFail("应取消旧账号详情") }
        catch is CancellationError { }
        do { _ = try await service.pronunciation(id: "7", accent: .uk); XCTFail("应取消旧账号发音") }
        catch is CancellationError { }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testSearchHTTPErrorAndMalformedResponseNeverBecomeNoResults() async throws {
        let responses = [
            MockHTTPResponse(statusCode: 500),
            MockHTTPResponse(chunks: [Data(#"{"items":[]}"#.utf8)]),
            MockHTTPResponse(chunks: [Data(#"[{"id":7,"word":"run"}]"#.utf8)]),
            MockHTTPResponse(chunks: [Data(#"[{"id":"7","word":"run","oxford":true}]"#.utf8)])
        ]
        for response in responses {
            let harness = try NetworkTestHarness { _ in response }
            do { _ = try await dictionaryTestService(harness).search(query: "run"); XCTFail("坏响应应报错") }
            catch is APIError { }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testUnauthorizedSearchReportsSessionThroughSharedClient() async throws {
        let center = NotificationCenter()
        let context = SessionContext()
        let notified = expectation(description: "词典请求复用统一 401 通知")
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { notification in
            let identity = notification.object as? UnauthorizedRequest
            XCTAssertEqual(identity?.sessionIdentifier, context.identifier)
            XCTAssertEqual(identity?.authorization, "Bearer dictionary-test-token")
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 401) }
        do { _ = try await dictionaryTestService(harness, context: context, center: center).search(query: "run"); XCTFail("401 必须失败") }
        catch APIError.http(let status, _, _) { XCTAssertEqual(status, 401) }
        await fulfillment(of: [notified], timeout: 2)
    }
}

/// origin 不含 /api/v1；真实路径拼接因此会在测试中被核对，防止前缀重复。
@MainActor
func dictionaryTestService(_ harness: NetworkTestHarness, context: SessionContext = SessionContext(),
                           center: NotificationCenter = NotificationCenter()) -> DictionaryService {
    DictionaryService(client: APIClient(tokenStore: InMemoryTokenStore(token: "dictionary-test-token"),
                                         session: harness.session,
                                         baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
                                         notificationCenter: center, sessionContext: context))
}

let dictionaryFullFixture = #"{"id":"9223372036854775806","word":"run","phonetic":"rʌn","definition":"v. move quickly\nn. an act of running","translation":"v. 跑\\nn. 奔跑","pos":"v.; n.","collins":5,"oxford":1,"bnc":120,"frq":90,"exchange":"p:ran/d:run/i:running/3:runs/s:runs/0:run/1:1","tags":"cet4 cet6","source":"ECDICT"}"#

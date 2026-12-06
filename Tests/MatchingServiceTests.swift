import Foundation
import XCTest
@testable import EnglishLearning

final class MatchingServiceTests: XCTestCase {
    func testEverySourceAndCountUsesExactGETParametersAndBearerWithoutCache() async throws {
        // 同时覆盖 9、11，避免只实现常见的 8/10/12 三个数量选项。
        for source in MatchingSource.allCases {
            for count in 8...12 {
                let harness = try NetworkTestHarness { request in
                    XCTAssertEqual(request.httpMethod, "GET")
                    XCTAssertEqual(request.url?.path, "/api/v1/matching/round")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer matching-test-token")
                    XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                    XCTAssertNil(request.httpBody)
                    XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                    var expected = ["source": source.rawValue, "count": String(count)]
                    if source == .book { expected["bookId"] = "9223372036854775806" }
                    XCTAssertEqual(try matchingQuery(request), expected)
                    return try matchingRoundResponse(count: count, available: count)
                }
                let round = try await MatchingService(client: matchingTestClient(harness)).round(
                    source: source, count: count, bookId: source == .book ? "9223372036854775806" : nil
                )
                XCTAssertEqual(round.items.count, count)
                XCTAssertEqual(round.requestedCount, count)
                XCTAssertEqual(round.availableCount, count)
                XCTAssertEqual(harness.requests.count, 1)
            }
        }
        // 正式 session 不保存 HTTP 响应；不是只有 mock session 恰好禁用了缓存。
        XCTAssertNil(APISession.shared.configuration.urlCache)
    }

    func testBooksReusesExistingEndpointAndWordbookDTO() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/books")
            XCTAssertTrue(try matchingQuery(request).isEmpty)
            return try matchingJSON([["id": "9007199254740993", "name": "练习词书", "wordCount": 50,
                                      "enabled": false, "newWordPriority": 10]])
        }
        let books = try await MatchingService(client: matchingTestClient(harness)).books()
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(books.first?.id, "9007199254740993")
        XCTAssertEqual(books.first?.name, "练习词书")
        XCTAssertEqual(books.first?.enabled, false, "未启用的词书也可用于配对练习")
    }

    func testInvalidCountAndBookCombinationsNeverReachNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法参数不能发出网络请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = MatchingService(client: matchingTestClient(harness))
        let requests: [(MatchingSource, Int, String?)] = [
            (.today, 7, nil), (.favorite, 13, nil), (.mistaken, 0, nil),
            (.book, 8, nil), (.book, 8, ""), (.book, 8, "0"), (.book, 8, "-1"),
            (.book, 8, "1&count=12"), (.book, 8, "９"), (.book, 8, "9223372036854775808"),
            (.today, 8, "42"), (.favorite, 8, "42"), (.mistaken, 8, "42")
        ]
        for (source, count, bookID) in requests {
            do {
                _ = try await service.round(source: source, count: count, bookId: bookID)
                XCTFail("应拒绝非法取题参数")
            } catch APIError.invalidRequest {
            } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testLargeStringIDAndMeaningAreDecodedWithoutClientRewriting() async throws {
        var items = matchingItems().map { ["id": $0.id, "word": $0.word, "meaning": $0.meaning] }
        items[0] = ["id": "9223372036854775806", "word": "café", "meaning": "咖啡馆\\n小餐馆"]
        let response = try matchingJSON(["items": items, "requestedCount": 8, "availableCount": 8])
        let harness = try NetworkTestHarness { _ in response }
        let round = try await MatchingService(client: matchingTestClient(harness)).round(source: .today, count: 8)
        XCTAssertEqual(round.items.first?.id, "9223372036854775806")
        XCTAssertEqual(round.items.first?.word, "café")
        XCTAssertEqual(round.items.first?.meaning, "咖啡馆\\n小餐馆", "直接展示 Matching DTO，不从词典重算释义")
    }

    func testInvalidRoundShapeIsRejectedInsteadOfCreatingUnfinishableCards() async throws {
        let valid = matchingItems().map { ["id": $0.id, "word": $0.word, "meaning": $0.meaning] }
        var duplicate = valid
        duplicate[1] = duplicate[0]
        var blank = valid
        blank[0]["meaning"] = " \n "
        let invalid: [[String: Any]] = [
            ["items": valid, "requestedCount": 9, "availableCount": 8],
            ["items": valid, "requestedCount": 8, "availableCount": 9],
            ["items": [], "requestedCount": 8, "availableCount": -1],
            ["items": [], "requestedCount": 8, "availableCount": 8],
            ["items": valid, "requestedCount": 8, "availableCount": 7],
            ["items": duplicate, "requestedCount": 8, "availableCount": 8],
            ["items": blank, "requestedCount": 8, "availableCount": 8]
        ]
        for value in invalid {
            let response = try matchingJSON(value)
            let harness = try NetworkTestHarness { _ in response }
            do {
                _ = try await MatchingService(client: matchingTestClient(harness)).round(source: .today, count: 8)
                XCTFail("响应结构不一致时不应开始练习")
            } catch APIError.invalidResponse {
            } catch { XCTFail("错误类型不符：\(error)") }
        }
    }

    func testHTTPAndDecodingFailuresDoNotAutomaticallyRetry() async throws {
        for response in [MockHTTPResponse(statusCode: 503), MockHTTPResponse(chunks: [Data("{}".utf8)])] {
            let harness = try NetworkTestHarness { _ in response }
            do {
                _ = try await MatchingService(client: matchingTestClient(harness)).round(source: .today, count: 10)
                XCTFail("失败不能返回一局空题")
            } catch {
                XCTAssertTrue(error is APIError)
            }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testOldSessionCannotFetchRoundsOrBooksWithNewAccountToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try matchingRoundResponse()
        }
        let client = matchingTestClient(harness, context: context, store: store)
        let oldService = MatchingService(client: client)
        await store.setToken("account-b")
        context.advance()
        for books in [false, true] {
            do {
                if books { _ = try await oldService.books() }
                else { _ = try await oldService.round(source: .today, count: 10) }
                XCTFail("旧页面不能借用新账号请求")
            } catch is CancellationError {
            } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        _ = try await MatchingService(client: client).round(source: .today, count: 10)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testSessionChangeWhileReadingTokenCancelsRequestBeforeSending() async throws {
        let context = SessionContext()
        let store = MatchingAdvancingTokenStore(context: context)
        let harness = try NetworkTestHarness { _ in
            XCTFail("读取 token 期间已换账号，不能发送旧页面请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let client = APIClient(tokenStore: store, session: harness.session,
                               baseURL: harness.baseURL, sessionContext: context)
        do {
            _ = try await MatchingService(client: client).round(source: .today, count: 10)
            XCTFail("应取消旧会话请求")
        } catch is CancellationError {
        } catch { XCTFail("错误类型不符：\(error)") }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

/// 模拟 Keychain 异步读取尚未结束时发生账号切换，验证服务确实绑定了最初会话。
private struct MatchingAdvancingTokenStore: TokenStore {
    let context: SessionContext
    func accessToken() async -> String? {
        context.advance()
        return "account-b"
    }
}

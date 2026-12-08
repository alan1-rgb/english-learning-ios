import Foundation
import XCTest
@testable import EnglishLearning

/// 覆盖“课文保存 → 生词本读回”的实际客户端请求链路；服务器响应由内存夹具提供。
@MainActor
final class WordbookFavoritesTests: XCTestCase {
    func testCollectedLessonWordCanBeReadBackFromFavorites() async throws {
        var saved = false
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer favorites-test-token")
            if request.httpMethod == "PUT" {
                XCTAssertEqual(request.url?.path, "/api/v1/lessons/8/words/7")
                saved = true
                return MockHTTPResponse(statusCode: 204)
            }
            XCTAssertEqual(request.url?.path, "/api/v1/me/words")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(query, [URLQueryItem(name: "filter", value: "favorite"), URLQueryItem(name: "limit", value: "50")])
            return MockHTTPResponse(chunks: [Data((saved ? Self.firstPage : #"{"items":[],"nextAfterId":null}"#).utf8)])
        }
        let client = client(harness)
        let favorites = WordbookFavoritesModel(service: WordbookService(client: client))
        await favorites.refresh()
        XCTAssertTrue(favorites.words.isEmpty)
        let collection = DictionaryCollectionModel(wordID: "7", service: DictionaryService(client: client),
            source: DictionaryLessonSource(lessonId: "8", contentVersion: 1, sentenceIndex: 0))
        await collection.collect()
        await favorites.refresh()
        XCTAssertEqual(favorites.words.map(\.id), ["7"])
        XCTAssertEqual(favorites.words.first?.word, "hello")
        XCTAssertEqual(favorites.words.first?.summary, "你好")
    }

    func testPaginationFailureRetriesSameCursorAndRefreshFailureRestartsFirstPage() async throws {
        var count = 0
        let harness = try NetworkTestHarness { request in
            count += 1
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
            let cursor = query?.first(where: { $0.name == "afterId" })?.value
            switch count {
            case 1, 5:
                XCTAssertNil(cursor)
                return MockHTTPResponse(chunks: [Data(Self.firstPage.utf8)])
            case 2:
                XCTAssertEqual(cursor, "7")
                return MockHTTPResponse(statusCode: 503)
            case 3:
                XCTAssertEqual(cursor, "7")
                return MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"9","word":"world","translation":"世界"}],"nextAfterId":"9"}"#.utf8)])
            case 4:
                XCTAssertNil(cursor)
                return MockHTTPResponse(statusCode: 503)
            default:
                XCTFail("不应自动重试或请求多余页")
                return MockHTTPResponse(statusCode: 500)
            }
        }
        let model = WordbookFavoritesModel(service: WordbookService(client: client(harness)))
        await model.refresh()
        await model.loadNext()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.words.map(\.id), ["7"])
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["7", "9"])
        await model.refresh()
        XCTAssertEqual(model.nextAfterId, "9", "刷新失败保留旧列表，但重试必须从首页开始")
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["7"])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 5)
    }

    func testOldAccountCannotReadFavorites() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in XCTFail("旧会话不能读取下一账号收藏"); return MockHTTPResponse() }
        let model = WordbookFavoritesModel(service: WordbookService(client: client(harness, context: context)))
        context.advance()
        await model.refresh()
        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertFalse(model.isLoading)
    }

    private func client(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> APIClient {
        APIClient(tokenStore: InMemoryTokenStore(token: "favorites-test-token"), session: harness.session,
                  baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
                  notificationCenter: NotificationCenter(), sessionContext: context)
    }

    private static let firstPage = #"{"items":[{"id":"7","word":"hello","translation":"你好","favorite":true}],"nextAfterId":"7"}"#
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 收藏测试使用真实 APIClient 和进程内 URLProtocol，确保路径、鉴权和成功状态都按实际请求执行。
@MainActor
final class DictionaryCollectionTests: XCTestCase {
    func testLessonCollectionPreservesSourceAndUsesAuthenticatedPUT() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/lessons/9223372036854775806/words/7")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer collection-test-token")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Int])
            XCTAssertEqual(body, ["contentVersion": 100, "sentenceIndex": 0])
            return MockHTTPResponse(statusCode: 204)
        }
        let source = DictionaryLessonSource(lessonId: "9223372036854775806", contentVersion: 100, sentenceIndex: 0)
        let model = DictionaryCollectionModel(wordID: "7", service: service(harness), source: source)
        XCTAssertFalse(model.collected)
        XCTAssertNil(model.notice)
        await model.collect()
        XCTAssertTrue(model.collected)
        XCTAssertNotNil(model.notice)
        XCTAssertNil(model.errorMessage)
        await model.collect()
        XCTAssertEqual(harness.requests.count, 1, "成功后的再次点击不能重复提交")
    }

    func testFailureDoesNotClaimSuccessAndRetryKeepsSource() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 409, chunks: [Data(#"{"code":"CONTENT_VERSION_CONFLICT","message":"课文已更新，请刷新后再操作"}"#.utf8)])
        }
        let model = DictionaryCollectionModel(wordID: "7", service: service(harness), source: source())
        await model.collect()
        XCTAssertFalse(model.collected)
        XCTAssertNil(model.notice)
        XCTAssertTrue(model.errorMessage?.contains("课文已更新") == true)
        XCTAssertFalse(model.isSaving)
        await model.collect()
        XCTAssertEqual(harness.requests.count, 2, "失败后原按钮必须可以再次请求")
        let first = try requestBodyData(XCTUnwrap(harness.requests.first))
        let second = try requestBodyData(XCTUnwrap(harness.requests.last))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: first) as? [String: Int],
                       try JSONSerialization.jsonObject(with: second) as? [String: Int])
    }

    func testInvalidSourceNeverSendsRequest() async throws {
        let harness = try NetworkTestHarness { _ in XCTFail("无效来源不得发请求"); return MockHTTPResponse() }
        let dictionary = service(harness)
        for source in [DictionaryLessonSource(lessonId: "../1", contentVersion: 1, sentenceIndex: 0),
                       DictionaryLessonSource(lessonId: "1", contentVersion: 0, sentenceIndex: 0),
                       DictionaryLessonSource(lessonId: "1", contentVersion: 101, sentenceIndex: 0),
                       DictionaryLessonSource(lessonId: "1", contentVersion: 1, sentenceIndex: -1),
                       DictionaryLessonSource(lessonId: "1", contentVersion: 1, sentenceIndex: 200)] {
            do {
                try await dictionary.collect(wordID: "7", source: source)
                XCTFail("应拒绝非法来源")
            } catch APIError.invalidRequest { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testOldAccountCannotCollectUsingNextAccount() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in XCTFail("旧会话不得发请求"); return MockHTTPResponse() }
        let model = DictionaryCollectionModel(wordID: "7", service: service(harness, context: context), source: source())
        context.advance()
        await model.collect()
        XCTAssertFalse(model.collected)
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isSaving)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testConcurrentCollectionClicksOnlySendOneRequest() async throws {
        let started = expectation(description: "收藏请求已发出")
        let stopped = expectation(description: "取消请求释放连接")
        let harness = try NetworkTestHarness { _ in
            started.fulfill()
            return MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
        }
        let model = DictionaryCollectionModel(wordID: "7", service: service(harness), source: source())
        let first = Task { await model.collect() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isSaving)
        await model.collect()
        XCTAssertEqual(harness.requests.count, 1, "在途保存不能由连点重复提交")
        first.cancel()
        await first.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(model.isSaving)
        XCTAssertFalse(model.collected)
        XCTAssertNil(model.notice)
    }

    func testBookListOnlyShowsCustomBooksAndAddsWithExistingService() async throws {
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.path, "/api/v1/books")
                return MockHTTPResponse(chunks: [Data(Self.books.utf8)])
            }
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/books/2/words/7")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer collection-test-token")
            return MockHTTPResponse(statusCode: 204)
        }
        let model = DictionaryCollectionModel(wordID: "7", service: service(harness), source: nil)
        await model.collect()
        XCTAssertTrue(harness.requests.isEmpty, "普通词典没有课文来源，不能伪造来源收藏")
        await model.loadBooks()
        XCTAssertEqual(model.books.map(\.id), ["2"])
        let book = try XCTUnwrap(model.books.first)
        await model.add(to: book)
        XCTAssertEqual(model.addedBookIDs, ["2"])
        XCTAssertEqual(model.notice, "已加入「自建词书」。")
        await model.add(to: book)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testBookFailureKeepsAddButtonAvailable() async throws {
        let harness = try NetworkTestHarness { request in
            request.httpMethod == "GET" ? MockHTTPResponse(chunks: [Data(Self.books.utf8)]) : MockHTTPResponse(statusCode: 503)
        }
        let model = DictionaryCollectionModel(wordID: "7", service: service(harness), source: nil)
        await model.loadBooks()
        let book = try XCTUnwrap(model.books.first)
        await model.add(to: book)
        XCTAssertTrue(model.addedBookIDs.isEmpty)
        XCTAssertNil(model.notice)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isSaving)
        await model.add(to: book)
        XCTAssertEqual(harness.requests.count, 3)
    }

    private func source() -> DictionaryLessonSource {
        DictionaryLessonSource(lessonId: "8", contentVersion: 3, sentenceIndex: 5)
    }

    private func service(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> DictionaryService {
        DictionaryService(client: APIClient(tokenStore: InMemoryTokenStore(token: "collection-test-token"),
            session: harness.session, baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(), sessionContext: context))
    }

    private static let books = #"[{"id":"1","name":"公共词书","type":"public","wordCount":2,"enabled":true,"newWordPriority":0},{"id":"2","name":"自建词书","type":"custom","wordCount":0,"enabled":false,"newWordPriority":0}]"#
}

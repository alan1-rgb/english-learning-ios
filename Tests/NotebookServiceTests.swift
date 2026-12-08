import Foundation
import XCTest
@testable import EnglishLearning

final class NotebookServiceTests: XCTestCase {
    func testFourFiltersCountsAndExactInitialAndContinuationQueries() async throws {
        let cursor = "0009223372036854775806:+/=&下一页"
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer wordbook-test-token")
            if request.url?.path == "/api/v1/me/words/counts" {
                XCTAssertEqual(try wordbookQuery(request), [:])
                return try notebookCounts(4_294_967_296, mistaken: 2, paused: 3, mastered: 4)
            }
            XCTAssertEqual(request.url?.path, "/api/v1/me/words")
            return try notebookPage([], next: cursor)
        }
        let service = notebookTestService(harness)
        // 显式列出业务值，避免生产枚举漏掉某一筛选时，测试也跟着少跑而仍然通过。
        let filters: [NotebookQueryFilter] = [.favorite, .mistaken, .paused, .mastered]
        // 页面页签可以减少，但网络协议仍完整保留四种查询。
        XCTAssertEqual(Set(NotebookQueryFilter.allCases.map(\.rawValue)), Set(["favorite", "mistaken", "paused", "mastered"]))
        for filter in filters {
            let first = try await service.words(filter: filter)
            let next = try XCTUnwrap(first.nextAfterId)
            XCTAssertEqual(next, cursor)
            _ = try await service.words(filter: filter, afterId: next)
        }
        let counts = try await service.counts()
        XCTAssertEqual(filters.map { counts[$0] }, [4_294_967_296, 2, 3, 4])
        XCTAssertEqual(harness.requests.count, 9)
        for (index, filter) in filters.enumerated() {
            XCTAssertEqual(try wordbookQuery(harness.requests[index * 2]), [
                "filter": filter.rawValue, "afterId": "0", "limit": "50"
            ])
            XCTAssertEqual(try wordbookQuery(harness.requests[index * 2 + 1]), [
                "filter": filter.rawValue, "afterId": cursor, "limit": "50"
            ])
        }
    }

    func testFullWordRowPreservesLargeStringAndIntegerIDsVersionsAndCursor() async throws {
        let large: Int64 = 9_223_372_036_854_775_806
        var numeric = notebookWordFixture(String(large), version: large)
        numeric["id"] = large
        let script = WordbookResponseScript([
            try notebookRows([notebookWordFixture(String(large), version: large)], next: String(large)),
            try notebookRows([numeric], next: large)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = notebookTestService(harness)
        // 同时覆盖 JSON 字符串和整数。值超过 Double 精确范围，任何浮点中转都会被断言捕获。
        for _ in 0..<2 {
            let page = try await service.words(filter: .favorite)
            let word = try XCTUnwrap(page.items.first)
            XCTAssertEqual(page.items.count, 1)
            XCTAssertEqual(page.nextAfterId, String(large))
            XCTAssertEqual(word.id, String(large))
            XCTAssertEqual(word.word, "word-\(large)")
            XCTAssertEqual(word.version, large)
            XCTAssertEqual(word.phonetic, "/wɜːd/")
            XCTAssertEqual(word.definition, "a unit of language")
            XCTAssertEqual(word.translation, "词语\\n单词")
            XCTAssertEqual(word.pos, "n.")
            XCTAssertEqual(word.collins, 3)
            XCTAssertEqual(word.oxford, 1)
            XCTAssertEqual(word.bnc, 100)
            XCTAssertEqual(word.frq, 200)
            XCTAssertEqual(word.exchange, "s:words")
            XCTAssertEqual(word.tags, "cet4 cet6")
            XCTAssertEqual(word.source, "dictionary")
            XCTAssertTrue(word.favorite)
            XCTAssertTrue(word.mistaken)
            XCTAssertEqual(word.status, .active)
            XCTAssertEqual(word.state, "REVIEW")
            XCTAssertEqual(word.dueAt, "2026-12-09T10:30:00Z")
            XCTAssertEqual(word.firstLearnedAt, "2026-12-01T08:00:00Z")
            XCTAssertEqual(word.summary, "词语\n单词")
            XCTAssertEqual(word.studyCard.wordId, word.id)
            XCTAssertEqual(word.studyCard.version, large)
            XCTAssertEqual(word.studyCard.dueAt, word.dueAt)
            XCTAssertEqual(word.studyCard.state, "REVIEW")
            XCTAssertEqual(word.studyWord.phonetic, word.phonetic)
            XCTAssertEqual(word.dictionaryWord.id, word.id)
            XCTAssertEqual(word.dictionaryWord.oxford, 1)
        }
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testNullableAndMissingWordRowFieldsAndDefinitionFallback() async throws {
        var nullRow = notebookWordFixture()
        var missingRow = notebookWordFixture("102")
        let optionalKeys = ["phonetic", "definition", "translation", "pos", "collins", "oxford", "bnc", "frq",
                            "exchange", "tags", "source", "dueAt", "firstLearnedAt", "state"]
        for key in optionalKeys {
            nullRow[key] = NSNull()
            missingRow.removeValue(forKey: key)
        }
        var fallback = missingRow
        fallback["id"] = "103"
        fallback["translation"] = "  \n "
        fallback["definition"] = "definition\\nsecond line"
        let response = try notebookRows([nullRow, missingRow, fallback])
        let harness = try NetworkTestHarness { _ in response }
        let page = try await notebookTestService(harness).words(filter: .favorite)
        XCTAssertEqual(page.items.count, 3)
        XCTAssertNil(page.nextAfterId)
        // null 与字段缺失都表示“没有资料”，不能让整页解码失败；state 按可空字符串处理。
        for word in page.items.prefix(2) {
            XCTAssertNil(word.phonetic)
            XCTAssertNil(word.definition)
            XCTAssertNil(word.translation)
            XCTAssertNil(word.pos)
            XCTAssertNil(word.collins)
            XCTAssertNil(word.oxford)
            XCTAssertNil(word.bnc)
            XCTAssertNil(word.frq)
            XCTAssertNil(word.exchange)
            XCTAssertNil(word.tags)
            XCTAssertNil(word.source)
            XCTAssertNil(word.dueAt)
            XCTAssertNil(word.firstLearnedAt)
            XCTAssertNil(word.state)
            XCTAssertEqual(word.summary, "暂无释义")
            XCTAssertEqual(word.version, 7)
            XCTAssertNil(word.studyCard.dueAt)
            XCTAssertEqual(word.studyCard.version, 7)
        }
        XCTAssertEqual(page.items.last?.summary, "definition\nsecond line")
    }

    func testBookmarkPatchContainsOnlyFavoriteAndAcceptsEmpty204() async throws {
        // 实心、空心书签分别发送 false、true；正文不能混入错词标记、状态或排期字段。
        for (action, value) in [(NotebookAction.unfavorite, false), (.favorite, true)] {
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.httpMethod, "PATCH")
                XCTAssertEqual(request.url?.path, "/api/v1/me/words/9223372036854775806")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), Set(["favorite"]))
                XCTAssertEqual(body["favorite"] as? Bool, value)
                return MockHTTPResponse(statusCode: 204)
            }
            try await notebookTestService(harness).updateFlag(wordId: "9223372036854775806", action: action)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testStatusPutUsesCamelCaseInt64ExpectedVersionAndDecodesBothIDForms() async throws {
        var word = try notebookModelFixture()
        word.version = 9_223_372_036_854_775_805
        let expectedVersion = word.version
        // 三个状态都走 PUT；回包 ID 同时验证字符串与 JSON 整数两种服务端表示。
        for (status, id) in [(NotebookStatus.paused, "101" as Any), (.mastered, Int64(101) as Any), (.active, "101" as Any)] {
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(request.url?.path, "/api/v1/me/words/101/status")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), Set(["status", "expectedVersion"]))
                XCTAssertEqual(body["status"] as? String, status.rawValue)
                XCTAssertEqual(body["expectedVersion"] as? Int64, expectedVersion)
                XCTAssertNil(body["expected_version"])
                return try notebookStatus(status, version: expectedVersion + 1, wordId: id)
            }
            let result = try await notebookTestService(harness).updateStatus(word: word, status: status)
            XCTAssertEqual(result.wordId, "101")
            XCTAssertEqual(result.status, status)
            XCTAssertEqual(result.version, expectedVersion + 1)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testOldAccountCannotSendReadsOrWritesAndNewServiceUsesNewToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try notebookPage(["202"])
        }
        let client = wordbookTestClient(harness, context: context, store: store)
        let oldService = NotebookService(client: client)
        let word = try notebookModelFixture()
        await store.setToken("account-b")
        context.advance()
        // 模拟旧页面在换账号后才被点击，每个读写入口都必须在发送请求前取消。
        let requests: [() async throws -> Void] = [
            { _ = try await oldService.words(filter: .favorite) },
            { _ = try await oldService.counts() },
            { _ = try await oldService.updateStatus(word: word, status: .paused) },
            { try await oldService.updateFlag(wordId: word.id, action: .unfavorite) },
            { try await oldService.updateFlag(wordId: word.id, action: .favorite) }
        ]
        for request in requests {
            do {
                try await request()
                XCTFail("旧账号的请求应被取消")
            } catch is CancellationError {
                // 取消代表会话已经失效，不是服务端业务错误。
            } catch {
                XCTFail("应为 CancellationError，实际为 \(error)")
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        let page = try await NotebookService(client: client).words(filter: .favorite)
        XCTAssertEqual(page.items.map(\.id), ["202"])
        XCTAssertEqual(harness.requests.count, 1)
    }
}

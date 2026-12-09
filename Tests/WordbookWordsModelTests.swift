import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class WordbookWordsModelTests: XCTestCase {
    func testCatalogTagFiltersBookPagesAndOpensExistingDictionaryDetail() async throws {
        // 从真实目录响应取标签，不能把词书元数据中的 cet4/cet6 冒充筛选目录。
        // 特殊字符和大小写必须原样经 URLQueryItem 发送；切回全部不带旧标签或游标。
        let token = "CET&词+"
        // JSON 同时包含字符串、整数和数组，显式声明 Any，避免 Swift 把嵌套字典推断成单一值类型。
        let catalogItems: [[String: Any]] = [["tag": token, "wordCount": 999]]
        let catalogResponse: [String: Any] = ["items": catalogItems, "message": "共享词库标签"]
        let script = WordbookResponseScript([
            try wordbookJSON(catalogResponse),
            try wordbookPage(["101"], next: "server-next"),
            try wordbookPage(["102"]),
            try wordbookJSON(wordbookWordFixture("102")),
            try wordbookPage(["201"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = wordbookTestService(harness)
        let dictionary = DictionaryService(client: service.client)
        let catalog = DictionaryTagsModel(fetch: { try await dictionary.tags() })
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: service)
        await catalog.loadIfNeeded()
        let item = try XCTUnwrap(catalog.tags.first)
        XCTAssertEqual(item.tag, token)
        XCTAssertEqual(catalog.explanation, "共享词库标签")
        await model.applyTag(item.tag)
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        let selectedWord = try XCTUnwrap(model.words.last)
        let detail = try await dictionary.word(id: selectedWord.id)
        XCTAssertEqual(detail.id, selectedWord.id)
        await model.applyTag("")
        XCTAssertEqual(model.words.map(\.id), ["201"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/word-tags", "/api/v1/books/42/words", "/api/v1/books/42/words",
            "/api/v1/words/102", "/api/v1/books/42/words"
        ])
        XCTAssertEqual(try wordbookQuery(harness.requests[1]), ["limit": "50", "tag": token])
        XCTAssertEqual(try wordbookQuery(harness.requests[2]), ["limit": "50", "tag": token, "afterId": "server-next"])
        XCTAssertEqual(try wordbookQuery(harness.requests[4]), ["limit": "50"])
    }

    func testCatalogFailureAndRetryLeaveBookRowsAndCursorUsable() async throws {
        // 目录服务故障不等于分页失败；先继续加载单词，再单独重试目录，已有行和游标不能丢。
        let catalogItems: [[String: Any]] = [["tag": "cet4", "wordCount": 5]]
        let script = WordbookResponseScript([
            try wordbookPage(["101"], next: "next"),
            MockHTTPResponse(statusCode: 503),
            try wordbookPage(["102"], next: "last"),
            try wordbookJSON(["items": catalogItems])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = wordbookTestService(harness)
        let dictionary = DictionaryService(client: service.client)
        let catalog = DictionaryTagsModel(fetch: { try await dictionary.tags() })
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: service)
        await model.loadIfNeeded()
        await catalog.loadIfNeeded()
        XCTAssertNotNil(catalog.errorMessage)
        XCTAssertFalse(catalog.hasLoaded)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.nextAfterId, "next")
        await model.loadMore()
        await catalog.refresh()
        XCTAssertNil(catalog.errorMessage)
        XCTAssertEqual(catalog.tags.map(\.tag), ["cet4"])
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertEqual(model.nextAfterId, "last")
        XCTAssertEqual(model.tag, "")
        XCTAssertEqual(harness.requests.count, 4)
    }

    func testOverlappingPagesDeduplicateAndReturnExactCursorLimitAndTag() async throws {
        let cursor = "opaque:+/=&下一页"
        let tag = "cet4&cet6+词"
        let script = WordbookResponseScript([
            try wordbookPage(["101", "102", "102"], next: cursor),
            try wordbookPage(["102", "103"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness))
        await model.applyTag(tag)
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertEqual(model.nextAfterId, cursor, "不足 50 条仍可能有下一页")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "102", "103"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        await model.loadMore()
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, 2)
        XCTAssertEqual(try harness.requests.map { try wordbookQuery($0) }, [
            ["limit": "50", "tag": tag], ["limit": "50", "tag": tag, "afterId": cursor]
        ])
        XCTAssertTrue(harness.requests.allSatisfy {
            $0.httpMethod == "GET" && $0.url?.path == "/api/v1/books/42/words"
        })
    }

    func testEmptyPageWithCursorContinuesAndCursorCycleStopsPagination() async throws {
        let script = WordbookResponseScript([
            try wordbookPage(["101"], next: "cursor-a"),
            try wordbookPage([], next: "cursor-b"),
            try wordbookPage(["102"], next: "cursor-a")
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness))
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertEqual(model.nextAfterId, "cursor-b", "空页不能取代服务端游标来判断结束")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertNil(model.nextAfterId, "服务端回到已消费游标时，应停止而非无限翻页")
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 3)
    }

    func testFailedNextPagePreservesRowsAndRetriesSameCursor() async throws {
        let script = WordbookResponseScript([
            try wordbookPage(["101"], next: "server-cursor"),
            MockHTTPResponse(statusCode: 500),
            try wordbookPage(["101", "102"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness))
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertEqual(model.nextAfterId, "server-cursor")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        // 两类错误彼此独立：非法标签不能覆盖先前的分页错误，也不能改掉待重试的游标。
        let pageError = model.errorMessage
        await model.applyTag("invalid tag")
        XCTAssertNotNil(model.tagError)
        XCTAssertEqual(model.errorMessage, pageError)
        XCTAssertEqual(model.nextAfterId, "server-cursor")
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 2, "失败后滚动事件不能自动反复请求")
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(try harness.requests.map { try wordbookQuery($0) }, [
            ["limit": "50"],
            ["limit": "50", "afterId": "server-cursor"],
            ["limit": "50", "afterId": "server-cursor"]
        ])
    }

    func testInitialAndRefreshFailuresRetryFirstPageRatherThanOldNextCursor() async throws {
        let script = WordbookResponseScript([
            MockHTTPResponse(statusCode: 503),
            try wordbookPage(["101"], next: "old-next"),
            MockHTTPResponse(statusCode: 500),
            try wordbookPage(["201"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness))
        await model.loadIfNeeded()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        await model.retry()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.errorMessage)
        await model.refresh()
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertEqual(model.nextAfterId, "old-next")
        XCTAssertNotNil(model.errorMessage)
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["201"], "刷新重试应替换旧列表，而非把新首屏追加进去")
        XCTAssertNil(model.nextAfterId)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.count, 4)
        for request in harness.requests {
            XCTAssertEqual(try wordbookQuery(request), ["limit": "50"])
        }
    }

    func testTagChangeClearsRowsAndCursorWhileOldCancellationCannotEndNewLoading() async throws {
        let oldStarted = expectation(description: "旧标签的下一页挂起")
        let newStarted = expectation(description: "新标签的首屏挂起")
        let script = WordbookResponseScript([
            try wordbookPage(["101"], next: "old-next"),
            MockHTTPResponse(keepsConnectionOpen: true),
            MockHTTPResponse(keepsConnectionOpen: true),
            try wordbookPage(["201"], next: "new-next")
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if response.keepsConnectionOpen {
                let query = try wordbookQuery(request)
                if query["tag"] == "cet6" { newStarted.fulfill() }
                else { oldStarted.fulfill() }
            }
            return response
        }
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness))
        await model.refresh()
        let oldPage = Task { await model.loadMore() }
        defer { oldPage.cancel() }
        await fulfillment(of: [oldStarted], timeout: 2)
        let newPage = Task { await model.applyTag("cet6") }
        defer { newPage.cancel() }
        await fulfillment(of: [newStarted], timeout: 2)
        // 请求尚未完成时就应清除旧标签结果，避免界面把旧词条显示在新筛选条件下。
        XCTAssertEqual(model.tag, "cet6")
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertNil(model.nextAfterId)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertTrue(model.isLoading)
        oldPage.cancel()
        await oldPage.value
        XCTAssertTrue(model.isLoading, "旧请求的 defer 不能结束新请求的加载状态")
        XCTAssertTrue(model.words.isEmpty)
        newPage.cancel()
        await newPage.value
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["201"])
        XCTAssertEqual(model.nextAfterId, "new-next")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(try harness.requests.map { try wordbookQuery($0) }, [
            ["limit": "50"], ["limit": "50", "afterId": "old-next"],
            ["limit": "50", "tag": "cet6"], ["limit": "50", "tag": "cet6"]
        ])
    }

    func testInvalidTagsKeepCurrentRowsAndClearingTagRestartsWithoutTagParameter() async throws {
        let script = WordbookResponseScript([
            try wordbookPage(["101"], next: "filtered-next"),
            try wordbookPage(["102"]), try wordbookPage(["201"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness))
        await model.applyTag("cet4")
        await model.applyTag("cet4")
        for invalid in ["cet4 cet6", "cet4\n", String(repeating: "x", count: 256)] {
            await model.applyTag(invalid)
            XCTAssertEqual(model.tag, "cet4")
            XCTAssertEqual(model.words.map(\.id), ["101"])
            XCTAssertEqual(model.nextAfterId, "filtered-next")
            XCTAssertNotNil(model.tagError)
            XCTAssertNil(model.errorMessage, "输入校验错误不能冒充分页网络失败")
        }
        XCTAssertEqual(harness.requests.count, 1)
        // 非法标签没有真正应用，用户仍应能翻看当前有效标签的下一页。
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertNotNil(model.tagError)
        await model.applyTag("cet4")
        XCTAssertNil(model.tagError, "修正回原标签也应清除表单错误，无需重复请求")
        XCTAssertEqual(harness.requests.count, 2)
        await model.applyTag("")
        XCTAssertEqual(model.tag, "")
        XCTAssertEqual(model.words.map(\.id), ["201"])
        XCTAssertNil(model.tagError)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertEqual(try wordbookQuery(XCTUnwrap(harness.requests.last)), ["limit": "50"])
    }

    func testSearchChangeDiscardsOldResultsAndDeduplicatesNewArray() async throws {
        let started = expectation(description: "旧查询挂起")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/words")
            let query = try wordbookQuery(request)
            if query["q"] == "old" {
                started.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true)
            }
            XCTAssertEqual(query, ["q": "new & word", "query": "new & word"])
            return try wordbookJSON([wordbookWordFixture("202"), wordbookWordFixture("202")])
        }
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness))
        model.updateSearchQuery("old")
        let oldSearch = Task { await model.search() }
        defer { oldSearch.cancel() }
        await fulfillment(of: [started], timeout: 2)
        model.updateSearchQuery("  new & word  ")
        XCTAssertTrue(model.searchResults.isEmpty)
        XCTAssertFalse(model.hasSearched)
        XCTAssertFalse(model.isSearching)
        await model.search()
        oldSearch.cancel()
        await oldSearch.value
        XCTAssertEqual(model.searchResults.map(\.id), ["202"])
        XCTAssertTrue(model.hasSearched)
        XCTAssertFalse(model.isSearching)
        XCTAssertNil(model.searchError)
        // 已显示结果后再次改文字，也必须立即清除结果，不能让用户误加旧查询中的词。
        model.updateSearchQuery("different")
        XCTAssertTrue(model.searchResults.isEmpty)
        XCTAssertFalse(model.hasSearched)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testLoadingTagFirstPageBlocksAddAndRemoveWithoutInvalidatingThatLoad() async throws {
        let started = expectation(description: "标签首屏挂起")
        let script = WordbookResponseScript([
            MockHTTPResponse(keepsConnectionOpen: true), try wordbookPage(["101"])
        ])
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET", "首屏在途时不能发送 PUT 或 DELETE")
            XCTAssertEqual(request.url?.path, "/api/v1/books/42/words")
            XCTAssertEqual(try wordbookQuery(request), ["limit": "50", "tag": "cet4"])
            let response = script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        var changes = 0
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness),
                                      membershipChanged: { changes += 1 })
        let loading = Task { await model.applyTag("cet4") }
        defer { loading.cancel() }
        await fulfillment(of: [started], timeout: 2)
        let candidate = try wordbookWordModelFixture("202")
        // 直接调用模型，模拟 UI 禁用生效前的点击。模型自身也必须拒绝修改，
        // 否则 beginMutation 会废弃唯一的首屏请求，失败 PUT 又无法恢复那次加载。
        await model.add(candidate)
        await model.remove(candidate)
        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertTrue(model.isLoading)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.isMutating)
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertTrue(model.addedWordIds.isEmpty)
        XCTAssertNil(model.mutationError)
        XCTAssertNil(model.notice)
        XCTAssertEqual(changes, 0)
        loading.cancel()
        await loading.value
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        await model.retry()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertEqual(model.tag, "cet4")
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET"])
    }

    func testAddConfirmsMembershipAndRefreshesAuthoritativeFilteredRowsAndCount() async throws {
        // 两轮分别模拟幂等 PUT（词数不变）和服务端已有其他变化（词数跳到 7）。
        // 这样能抓住客户端一律把 2 加成 3 的错误，且无需假设 PUT 会返回“是否新插入”。
        for authoritativeCount in [Int64(2), Int64(7)] {
            let script = WordbookResponseScript([
                try wordbookJSON([wordbookFixture()]),
                try wordbookPage(["101"], next: "old-next"),
                MockHTTPResponse(statusCode: 204),
                try wordbookPage(["303"], next: "fresh-next"),
                try wordbookJSON([wordbookFixture(count: authoritativeCount)])
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let service = wordbookTestService(harness)
            let list = WordbookListModel(service: service)
            await list.refresh()
            let model = WordbookWordsModel(book: try XCTUnwrap(list.books.first), service: service,
                                          membershipChanged: { await list.refresh() })
            await model.applyTag("cet4")
            let alreadyVisible = try XCTUnwrap(model.words.first)
            await model.add(alreadyVisible)
            XCTAssertEqual(harness.requests.count, 2, "已在当前列表中的词无需再次 PUT")
            let candidate = try wordbookWordModelFixture("202")
            await model.add(candidate)
            XCTAssertTrue(model.isKnownMember("202"))
            XCTAssertEqual(model.addedWordIds, Set(["202"]))
            XCTAssertNotNil(model.notice)
            XCTAssertNil(model.mutationError)
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isMutating)
            XCTAssertEqual(model.words.map(\.id), ["303"], "不能把搜索候选直接插入可能不匹配标签的分页")
            XCTAssertEqual(model.nextAfterId, "fresh-next")
            XCTAssertEqual(list.books.first?.wordCount, authoritativeCount)
            await model.add(candidate)
            XCTAssertEqual(harness.requests.count, 5, "已确认加词再次点击不应重发或盲加词数")
            XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "PUT", "GET", "GET"])
            XCTAssertEqual(harness.requests.map { $0.url?.path }, [
                "/api/v1/books", "/api/v1/books/42/words", "/api/v1/books/42/words/202",
                "/api/v1/books/42/words", "/api/v1/books"
            ])
            for request in harness.requests.filter({ $0.url?.path == "/api/v1/books/42/words" }) {
                XCTAssertEqual(try wordbookQuery(request), ["limit": "50", "tag": "cet4"])
            }
        }
    }

    func testAddSuccessWithFailedPageRefreshStaysConfirmedAndRetryDoesNotPutAgain() async throws {
        let script = WordbookResponseScript([
            try wordbookJSON([wordbookFixture()]), try wordbookPage(["101"], next: "old-next"),
            MockHTTPResponse(statusCode: 204), MockHTTPResponse(statusCode: 500),
            try wordbookJSON([wordbookFixture(count: 3)]), try wordbookPage(["101", "202"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = wordbookTestService(harness)
        let list = WordbookListModel(service: service)
        await list.refresh()
        let model = WordbookWordsModel(book: try XCTUnwrap(list.books.first), service: service,
                                      membershipChanged: { await list.refresh() })
        await model.refresh()
        let candidate = try wordbookWordModelFixture("202")
        await model.add(candidate)
        XCTAssertTrue(model.isKnownMember("202"))
        XCTAssertNotNil(model.notice)
        XCTAssertNil(model.mutationError, "加词已成功，首屏 GET 失败应独立作为加载错误")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertEqual(list.books.first?.wordCount, 3, "首屏失败不应阻止刷新权威词数")
        await model.add(candidate)
        XCTAssertEqual(harness.requests.count, 5)
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["101", "202"])
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "PUT", "GET", "GET", "GET"])
        XCTAssertEqual(try wordbookQuery(XCTUnwrap(harness.requests.last)), ["limit": "50"])
    }

    func testFailedAddDoesNotConfirmMembershipRefreshOrChangeRows() async throws {
        let script = WordbookResponseScript([
            try wordbookPage(["101"], next: "next"), MockHTTPResponse(statusCode: 500)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        var changes = 0
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness),
                                      membershipChanged: { changes += 1 })
        await model.refresh()
        await model.add(try wordbookWordModelFixture("202"))
        XCTAssertFalse(model.isKnownMember("202"))
        XCTAssertTrue(model.addedWordIds.isEmpty)
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertEqual(model.nextAfterId, "next")
        XCTAssertNotNil(model.mutationError)
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isMutating)
        XCTAssertEqual(changes, 0)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "PUT"])
    }

    func testDelete204RemovesRowImmediatelyBeforeCountRefreshCompletes() async throws {
        let refreshStarted = expectation(description: "DELETE 成功后的词数刷新已挂起")
        let script = WordbookResponseScript([
            try wordbookJSON([wordbookFixture()]), try wordbookPage(["101", "102"], next: "next"),
            MockHTTPResponse(statusCode: 204), MockHTTPResponse(keepsConnectionOpen: true)
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if response.keepsConnectionOpen { refreshStarted.fulfill() }
            return response
        }
        let service = wordbookTestService(harness)
        let list = WordbookListModel(service: service)
        await list.refresh()
        let model = WordbookWordsModel(book: try XCTUnwrap(list.books.first), service: service,
                                      membershipChanged: { await list.refresh() })
        await model.refresh()
        let removed = try XCTUnwrap(model.words.first)
        let removal = Task { await model.remove(removed) }
        defer { removal.cancel() }
        await fulfillment(of: [refreshStarted], timeout: 2)
        // 列表回调还在等网络时，204 已确认的词应立即消失，不依赖下一次 GET 才移除。
        XCTAssertEqual(model.words.map(\.id), ["102"])
        XCTAssertEqual(model.nextAfterId, "next")
        XCTAssertFalse(model.isKnownMember("101"))
        XCTAssertEqual(model.notice, WordbookInput.removalMessage)
        XCTAssertNil(model.mutationError)
        XCTAssertTrue(list.isLoading)
        removal.cancel()
        await removal.value
        XCTAssertFalse(model.isMutating)
        XCTAssertNil(model.mutationError)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "DELETE", "GET"])
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/books", "/api/v1/books/42/words", "/api/v1/books/42/words/101", "/api/v1/books"
        ])
    }

    func testFailedDeleteKeepsExactRowsAndPositionAndCanRetry() async throws {
        let script = WordbookResponseScript([
            try wordbookPage(["101", "102", "103"], next: "next"),
            MockHTTPResponse(statusCode: 500), MockHTTPResponse(statusCode: 204)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        var changes = 0
        let model = WordbookWordsModel(book: try wordbookModelFixture(), service: wordbookTestService(harness),
                                      membershipChanged: { changes += 1 })
        await model.refresh()
        let original = model.words
        let removed = try XCTUnwrap(model.words.first(where: { $0.id == "102" }))
        await model.remove(removed)
        XCTAssertEqual(model.words, original, "删除失败不能丢行、重排或丢失字段")
        XCTAssertEqual(model.nextAfterId, "next")
        XCTAssertTrue(model.isKnownMember("102"))
        XCTAssertNotNil(model.mutationError)
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.isMutating)
        XCTAssertEqual(changes, 0)
        await model.remove(removed)
        XCTAssertEqual(model.words.map(\.id), ["101", "103"])
        XCTAssertFalse(model.isKnownMember("102"))
        XCTAssertNil(model.mutationError)
        XCTAssertEqual(model.notice, WordbookInput.removalMessage)
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "DELETE", "DELETE"])
        for request in harness.requests.filter({ $0.httpMethod == "DELETE" }) {
            XCTAssertEqual(request.url?.path, "/api/v1/books/42/words/102")
        }
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 用真实网络客户端检查 URL 与解码，用可控闭包检查分页；所有闸门都显式释放，不依赖 sleep 猜时序。
@MainActor
final class DictionaryBrowseTests: XCTestCase {
    func testBrowseGETEncodesRawTagAndReturnsLargeCursorUnchanged() async throws {
        let tag = " CET4 & + / ? # % 中文 "
        let cursor = "9223372036854775806"
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/words/browse")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dictionary-test-token")
            let components = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            let afterID = try XCTUnwrap(components.queryItems?.first { $0.name == "afterId" }?.value)
            XCTAssertEqual(components.queryItems, [
                URLQueryItem(name: "afterId", value: afterID),
                URLQueryItem(name: "limit", value: "50"),
                URLQueryItem(name: "tag", value: tag)
            ])
            XCTAssertNil(components.fragment, "标签中的 # 必须属于参数内容，不能变成 URL 片段")
            switch afterID {
            case "0":
                // 最后一行 ID 故意不同于游标，避免实现误用行 ID 推算下一页。
                return MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"7","word":"run"}],"nextAfterId":"9223372036854775806"}"#.utf8)])
            case cursor:
                return MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"8","word":"walk"}],"nextAfterId":null}"#.utf8)])
            default:
                XCTFail("游标必须原样回传，收到 \(afterID)")
                return MockHTTPResponse(statusCode: 400)
            }
        }
        let service = dictionaryTestService(harness)
        let model = DictionaryBrowseModel(tag: tag, fetch: service.browse)
        await model.loadIfNeeded()
        XCTAssertEqual(model.tag, tag)
        XCTAssertEqual(model.words.map(\.id), ["7"])
        XCTAssertEqual(model.nextAfterId, cursor)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.errorMessage)
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["7", "8"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testNilTagOmitsQueryParameterAndDefaultFirstPageUsesZeroAndFifty() async throws {
        let harness = try NetworkTestHarness { request in
            let components = try XCTUnwrap(URLComponents(url: XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
            XCTAssertEqual(components.queryItems, [URLQueryItem(name: "afterId", value: "0"),
                                                  URLQueryItem(name: "limit", value: "50")])
            return MockHTTPResponse(chunks: [Data(#"{"items":[],"nextAfterId":null}"#.utf8)])
        }
        // 不传 afterId，专门检查服务默认参数；nil 标签应彻底省略，不能发送 tag= 或 "nil"。
        let page = try await dictionaryTestService(harness).browse(tag: nil)
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertNil(page.nextAfterId)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testShortAndEmptyPagesContinueUntilCursorIsNil() async throws {
        let firstWord = try dictionaryTestWord(id: "1")
        let lastWord = try dictionaryTestWord(id: "2")
        var cursors: [String] = []
        let model = DictionaryBrowseModel(tag: nil, fetch: { tag, cursor in
            XCTAssertNil(tag)
            cursors.append(cursor)
            switch cursor {
            case "0": return DictionaryBrowsePage(items: [firstWord], nextAfterId: "100")
            case "100": return DictionaryBrowsePage(items: [], nextAfterId: "200")
            case "200": return DictionaryBrowsePage(items: [lastWord], nextAfterId: nil)
            default: XCTFail("不应请求未知游标"); return DictionaryBrowsePage(items: [], nextAfterId: nil)
            }
        })
        await model.loadIfNeeded()
        XCTAssertEqual(model.nextAfterId, "100", "只有一条的短页也可以有下一页")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["1"])
        XCTAssertEqual(model.nextAfterId, "200", "空页不等于分页结束，仍需采用服务器的新游标")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["1", "2"])
        XCTAssertNil(model.nextAfterId)
        await model.loadMore()
        await model.loadIfNeeded()
        XCTAssertEqual(cursors, ["0", "100", "200"])
        XCTAssertNil(model.errorMessage)
    }

    func testOverlappingPagesDeduplicateIDsAndPreserveFirstOccurrenceOrder() async throws {
        let first = try dictionaryTestWord(id: "3", word: "first")
        let second = try dictionaryTestWord(id: "1", word: "second")
        let duplicate = try dictionaryTestWord(id: "3", word: "changed")
        let third = try dictionaryTestWord(id: "2", word: "third")
        var cursors: [String] = []
        let model = DictionaryBrowseModel(tag: "cet4", fetch: { _, cursor in
            cursors.append(cursor)
            return cursor == "0"
                ? DictionaryBrowsePage(items: [first, second, duplicate], nextAfterId: "100")
                : DictionaryBrowsePage(items: [duplicate, third, second, third], nextAfterId: nil)
        })
        await model.loadIfNeeded()
        XCTAssertEqual(model.words.map(\.id), ["3", "1"], "同一页的重复 ID 也必须去重")
        await model.loadMore()
        // 使用非排序 ID，且相同 ID 的内容不同，才能检出排序或保留最后一次出现的错误实现。
        XCTAssertEqual(model.words.map(\.id), ["3", "1", "2"])
        XCTAssertEqual(model.words.map(\.word), ["first", "second", "third"])
        XCTAssertEqual(cursors, ["0", "100"])
    }

    func testNilRepeatedAndCyclicCursorsStopFurtherRequests() async {
        // 分别覆盖正常结束、首屏指回 0、下一页指回自身，以及多页后指回旧游标。
        let cases: [(responses: [String?], requests: [String])] = [
            ([nil], ["0"]), (["0"], ["0"]),
            (["100", "100"], ["0", "100"]),
            (["100", "200", "100"], ["0", "100", "200"])
        ]
        for scenario in cases {
            var cursors: [String] = []
            let model = DictionaryBrowseModel(tag: nil, fetch: { _, cursor in
                let index = cursors.count
                cursors.append(cursor)
                guard index < scenario.responses.count else {
                    XCTFail("终止后不应继续请求：\(cursors)")
                    return DictionaryBrowsePage(items: [], nextAfterId: nil)
                }
                return DictionaryBrowsePage(items: [], nextAfterId: scenario.responses[index])
            })
            await model.loadIfNeeded()
            for _ in scenario.responses { await model.loadMore() }
            await model.loadMore()
            XCTAssertEqual(cursors, scenario.requests)
            XCTAssertTrue(model.hasLoaded)
            XCTAssertNil(model.nextAfterId)
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
        }
    }

    func testPageFailureKeepsRowsAndRetriesSameCursorOnlyOnExplicitRetry() async throws {
        let first = try dictionaryTestWord(id: "1")
        let next = try dictionaryTestWord(id: "2")
        let cursor = "9007199254740993"
        var cursors: [String] = []
        let model = DictionaryBrowseModel(tag: "cet4", fetch: { _, afterID in
            cursors.append(afterID)
            if cursors.count == 1 { return DictionaryBrowsePage(items: [first], nextAfterId: cursor) }
            if cursors.count == 2 { throw URLError(.timedOut) }
            return DictionaryBrowsePage(items: [next], nextAfterId: nil)
        })
        await model.loadIfNeeded()
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["1"])
        XCTAssertEqual(model.nextAfterId, cursor)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        // 列表行重新出现可能自动触发 loadMore；出错时应等待用户明确重试，避免无限请求。
        await model.loadMore()
        XCTAssertEqual(cursors, ["0", cursor])
        await model.retry()
        XCTAssertEqual(cursors, ["0", cursor, cursor])
        XCTAssertEqual(model.words.map(\.id), ["1", "2"])
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.nextAfterId)
        XCTAssertFalse(model.isLoading)
    }

    func testFailedRefreshRetriesZeroReplacesRowsAndResetsCursorHistory() async throws {
        let old = try dictionaryTestWord(id: "1")
        let oldNext = try dictionaryTestWord(id: "2")
        let fresh = try dictionaryTestWord(id: "3")
        let freshNext = try dictionaryTestWord(id: "4")
        var cursors: [String] = []
        let model = DictionaryBrowseModel(tag: "cet4", fetch: { _, cursor in
            cursors.append(cursor)
            switch cursors.count {
            case 1: return DictionaryBrowsePage(items: [old], nextAfterId: "100")
            case 2: return DictionaryBrowsePage(items: [oldNext], nextAfterId: "200")
            case 3: throw URLError(.notConnectedToInternet)
            case 4: return DictionaryBrowsePage(items: [fresh], nextAfterId: "100")
            default: return DictionaryBrowsePage(items: [freshNext], nextAfterId: nil)
            }
        })
        await model.loadIfNeeded()
        await model.loadMore()
        await model.refresh()
        XCTAssertEqual(model.words.map(\.id), ["1", "2"])
        XCTAssertEqual(model.nextAfterId, "200")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        await model.loadMore()
        XCTAssertEqual(cursors, ["0", "100", "0"])
        await model.retry()
        XCTAssertEqual(cursors, ["0", "100", "0", "0"], "刷新失败必须重试首屏，不能接着旧游标 200 翻页")
        XCTAssertEqual(model.words.map(\.id), ["3"], "刷新成功应替换整页，而不是追加新行")
        XCTAssertEqual(model.nextAfterId, "100", "刷新后应清除旧历史，允许再次使用旧页面曾访问的游标")
        XCTAssertNil(model.errorMessage)
        await model.loadMore()
        XCTAssertEqual(cursors, ["0", "100", "0", "0", "100"])
        XCTAssertEqual(model.words.map(\.id), ["3", "4"])
        XCTAssertNil(model.nextAfterId)
    }

    func testInitialFailureRemainsUnloadedAndRetryStartsAtZero() async throws {
        let word = try dictionaryTestWord()
        var cursors: [String] = []
        let model = DictionaryBrowseModel(tag: nil, fetch: { _, cursor in
            cursors.append(cursor)
            if cursors.count == 1 { throw URLError(.notConnectedToInternet) }
            return DictionaryBrowsePage(items: [word], nextAfterId: nil)
        })
        await model.loadIfNeeded()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertNil(model.nextAfterId)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        await model.loadMore()
        XCTAssertEqual(cursors, ["0"])
        await model.retry()
        XCTAssertEqual(cursors, ["0", "0"])
        XCTAssertEqual(model.words.map(\.id), [word.id])
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.errorMessage)
    }

    func testRepeatedInitialLoadAndNextPageClicksDoNotDuplicatePendingFetches() async throws {
        let firstGate = DictionaryTestGate()
        let nextGate = DictionaryTestGate()
        defer { firstGate.releaseAll(); nextGate.releaseAll() }
        var cursors: [String] = []
        let model = DictionaryBrowseModel(tag: nil, fetch: { _, cursor in
            cursors.append(cursor)
            if cursor == "0" {
                try await firstGate.wait()
                return DictionaryBrowsePage(items: [], nextAfterId: "100")
            }
            try await nextGate.wait()
            return DictionaryBrowsePage(items: [], nextAfterId: nil)
        })
        let first = Task { await model.loadIfNeeded() }
        try await firstGate.waitForCount(1)
        XCTAssertTrue(model.isLoading)
        await model.loadIfNeeded()
        await model.loadMore()
        await model.retry()
        XCTAssertEqual(cursors, ["0"])
        firstGate.releaseAll()
        await first.value

        let next = Task { await model.loadMore() }
        try await nextGate.waitForCount(1)
        XCTAssertTrue(model.isLoading)
        await model.loadMore()
        await model.loadMore()
        await model.loadIfNeeded()
        await model.retry()
        XCTAssertEqual(cursors, ["0", "100"], "在途翻页不能因连点或自动加载重复发出")
        nextGate.releaseAll()
        await next.value
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    func testCancelledPageAndPageRemovalKeepRowsAndAllowSameCursorAgain() async throws {
        let first = try dictionaryTestWord(id: "1")
        let next = try dictionaryTestWord(id: "2")
        for leavePage in [false, true] {
            let gate = DictionaryTestGate()
            defer { gate.releaseAll() }
            var cursors: [String] = []
            let model = DictionaryBrowseModel(tag: nil, fetch: { _, cursor in
                cursors.append(cursor)
                if cursor == "0" { return DictionaryBrowsePage(items: [first], nextAfterId: "100") }
                if cursors.count == 2 { try await gate.wait() }
                return DictionaryBrowsePage(items: [next], nextAfterId: nil)
            })
            await model.loadIfNeeded()
            let pending = Task { await model.loadMore() }
            try await gate.waitForCount(1)
            if leavePage { model.cancel() } else { pending.cancel() }
            gate.releaseAll()
            await pending.value
            XCTAssertEqual(model.words.map(\.id), ["1"], "取消后迟到成功也不能追加行")
            XCTAssertEqual(model.nextAfterId, "100")
            XCTAssertTrue(model.hasLoaded)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.errorMessage)
            await model.loadMore()
            XCTAssertEqual(cursors, ["0", "100", "100"])
            XCTAssertEqual(model.words.map(\.id), ["1", "2"])
            XCTAssertNil(model.nextAfterId)
        }
    }

    func testLatePageSuccessOrFailureCannotOverwriteSuccessfulRefresh() async throws {
        let old = try dictionaryTestWord(id: "1")
        let stale = try dictionaryTestWord(id: "2")
        let fresh = try dictionaryTestWord(id: "3")
        let freshNext = try dictionaryTestWord(id: "4")
        for failOldPage in [false, true] {
            let gate = DictionaryTestGate()
            defer { gate.releaseAll() }
            var cursors: [String] = []
            let model = DictionaryBrowseModel(tag: "cet4", fetch: { _, cursor in
                cursors.append(cursor)
                if cursors.count == 1 { return DictionaryBrowsePage(items: [old], nextAfterId: "100") }
                if cursor == "100" {
                    try await gate.wait()
                    if failOldPage { throw URLError(.timedOut) }
                    return DictionaryBrowsePage(items: [stale], nextAfterId: "999")
                }
                if cursor == "0" { return DictionaryBrowsePage(items: [fresh], nextAfterId: "300") }
                return DictionaryBrowsePage(items: [freshNext], nextAfterId: nil)
            })
            await model.loadIfNeeded()
            let pending = Task { await model.loadMore() }
            try await gate.waitForCount(1)
            await model.refresh()
            gate.releaseAll()
            await pending.value
            XCTAssertEqual(model.words.map(\.id), ["3"])
            XCTAssertEqual(model.nextAfterId, "300")
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
            // 不只检查界面快照，还继续翻一页，确认旧响应没有污染刷新后的游标状态。
            await model.loadMore()
            XCTAssertEqual(cursors, ["0", "100", "0", "300"])
            XCTAssertEqual(model.words.map(\.id), ["3", "4"])
        }
    }

    func testLatePageFailureCannotStopRefreshThatIsStillPending() async throws {
        let pageGate = DictionaryTestGate()
        let refreshGate = DictionaryTestGate()
        defer { pageGate.releaseAll(); refreshGate.releaseAll() }
        let old = try dictionaryTestWord(id: "1")
        let fresh = try dictionaryTestWord(id: "2")
        var cursors: [String] = []
        let model = DictionaryBrowseModel(tag: nil, fetch: { _, cursor in
            cursors.append(cursor)
            if cursors.count == 1 { return DictionaryBrowsePage(items: [old], nextAfterId: "100") }
            if cursor == "100" {
                try await pageGate.wait()
                throw URLError(.timedOut)
            }
            try await refreshGate.wait()
            return DictionaryBrowsePage(items: [fresh], nextAfterId: nil)
        })
        await model.loadIfNeeded()
        let page = Task { await model.loadMore() }
        try await pageGate.waitForCount(1)
        let refresh = Task { await model.refresh() }
        try await refreshGate.waitForCount(1)
        pageGate.releaseAll()
        await page.value
        XCTAssertTrue(model.isLoading, "旧翻页的清理逻辑不能关闭仍在途的刷新提示")
        XCTAssertEqual(model.words.map(\.id), ["1"])
        XCTAssertNil(model.errorMessage)
        await model.loadMore()
        await model.retry()
        XCTAssertEqual(cursors, ["0", "100", "0"])
        refreshGate.releaseAll()
        await refresh.value
        XCTAssertEqual(model.words.map(\.id), ["2"])
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.nextAfterId)
        XCTAssertNil(model.errorMessage)
    }

    func testOldAccountCannotRequestFirstOrNextBrowsePage() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧账号的浏览服务不得发出网络请求")
            return MockHTTPResponse()
        }
        let service = dictionaryTestService(harness, context: context)
        context.advance()
        for cursor in ["0", "9223372036854775806"] {
            do {
                _ = try await service.browse(tag: "cet4", afterId: cursor)
                XCTFail("切换账号后，旧首屏与旧翻页都应取消")
            } catch is CancellationError { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testBrowsedWordIDLoadsExistingDetailAndAddsToCustomBookWithoutLessonSource() async throws {
        let wordID = "9223372036854775806"
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dictionary-test-token")
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/api/v1/words/browse"):
                return MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"9223372036854775806","word":"run"}],"nextAfterId":null}"#.utf8)])
            case ("GET", "/api/v1/words/9223372036854775806"):
                XCTAssertNil(request.url?.query)
                return MockHTTPResponse(chunks: [Data(dictionaryFullFixture.utf8)])
            case ("GET", "/api/v1/books"):
                return MockHTTPResponse(chunks: [Data(#"[{"id":"1","name":"公共词书","type":"public","wordCount":2,"enabled":true,"newWordPriority":0},{"id":"2","name":"自建词书","type":"custom","wordCount":0,"enabled":false,"newWordPriority":0}]"#.utf8)])
            case ("PUT", "/api/v1/books/2/words/9223372036854775806"):
                XCTAssertNil(request.url?.query)
                return MockHTTPResponse(statusCode: 204)
            default:
                XCTFail("浏览收藏不应搜索词面或伪造课文来源：\(request)")
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = dictionaryTestService(harness)
        let browse = DictionaryBrowseModel(tag: nil, fetch: service.browse)
        await browse.loadIfNeeded()
        let row = try XCTUnwrap(browse.words.first)
        XCTAssertEqual(row.id, wordID)
        XCTAssertNil(row.definition, "列表夹具只有摘要，详情字段必须由详情接口补充")

        let detail = DictionaryDetailModel(fetch: service.word)
        await detail.load(id: row.id)
        let word = try XCTUnwrap(detail.word)
        XCTAssertEqual(word.id, row.id)
        XCTAssertEqual(word.definitionLines, ["v. move quickly", "n. an act of running"])
        XCTAssertNil(detail.errorMessage)

        // 把实际返回的 ID 交给已有收藏模型，不另写收藏逻辑；普通浏览没有课文来源。
        let collection = DictionaryCollectionModel(wordID: word.id, service: service, source: nil)
        XCTAssertNil(collection.source)
        await collection.collect()
        XCTAssertEqual(harness.requests.count, 2, "source 为 nil 时不能请求课文收藏接口")
        await collection.loadBooks()
        XCTAssertTrue(collection.hasLoadedBooks)
        XCTAssertNil(collection.booksError)
        XCTAssertEqual(collection.books.map(\.id), ["2"], "只允许加入自建词书")
        let book = try XCTUnwrap(collection.books.first)
        await collection.add(to: book)
        XCTAssertEqual(collection.addedBookIDs, Set(["2"]))
        XCTAssertEqual(collection.notice, "已加入「自建词书」。")
        XCTAssertNil(collection.errorMessage)
        XCTAssertFalse(collection.isSaving)
        XCTAssertFalse(collection.collected, "加入自建词书与带课文来源的收藏使用不同状态")
        await collection.add(to: book)
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/words/browse", "/api/v1/words/\(wordID)",
            "/api/v1/books", "/api/v1/books/2/words/\(wordID)"
        ], "再次点击已加入的词书不能重复提交")
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "GET", "PUT"])
    }
}

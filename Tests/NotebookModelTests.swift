import Foundation
import Combine
import XCTest
@testable import EnglishLearning

@MainActor
final class NotebookModelTests: XCTestCase {
    func testThreeTabsAndBatchEntryMapping() {
        // 明确列出三个页面入口，防止删除了暂停按钮却仍从 allCases 生成第四个页签。
        XCTAssertEqual(NotebookFilter.allCases, [.favorite, .mistaken, .mastered])
        XCTAssertEqual(NotebookFilter.allCases.map(\.title), ["生词", "错词", "已掌握"])
        XCTAssertEqual(NotebookFilter.allCases.filter(\.supportsPractice), [.favorite, .mistaken])
        XCTAssertEqual(Set(NotebookAction.allCases), Set([.favorite, .unfavorite, .master]))
    }

    func testStatusMappingCoversEveryFlagCombinationIncludingUnfavoritedPausedWords() throws {
        // 收藏、错词是独立标记，不能假设暂停词一定已经收藏；掌握必须覆盖所有标记组合。
        for status in [NotebookStatus.active, .paused, .mastered] {
            for favorite in [false, true] {
                for mistaken in [false, true] {
                    let data = try JSONSerialization.data(withJSONObject: notebookWordFixture(
                        status: status, favorite: favorite, mistaken: mistaken
                    ))
                    let word = try JSONDecoder().decode(NotebookWord.self, from: data)
                    XCTAssertEqual(NotebookFilter.favorite.contains(word), status != .mastered && (favorite || status == .paused))
                    XCTAssertEqual(NotebookFilter.mistaken.contains(word), status != .mastered && mistaken)
                    XCTAssertEqual(NotebookFilter.mastered.contains(word), status == .mastered)
                }
            }
        }
    }

    func testFavoriteThenPausedPagesDeduplicateAndPreserveOpaqueCursors() async throws {
        let cursor = "0009223372036854775806:+/=&下一页"
        let script = WordbookResponseScript([
            try notebookRows([notebookWordFixture("101"), notebookWordFixture("102", status: .mastered)], next: cursor),
            try notebookCounts(),
            try notebookPage(["101", "103"]),
            try notebookRows([notebookWordFixture("103", status: .paused),
                              notebookWordFixture("104", status: .paused, favorite: false)], next: cursor),
            try notebookRows([notebookWordFixture("104", status: .paused, favorite: false),
                              notebookWordFixture("105", status: .paused, favorite: false)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        XCTAssertEqual(model.words.map(\.id), ["101"], "掌握词即使仍有收藏标记也不能回到生词")
        XCTAssertEqual(model.nextAfterId, cursor)
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "103"])
        XCTAssertEqual(model.nextAfterId, "0", "收藏流结束后必须继续暂停流首屏")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "103", "104"])
        XCTAssertEqual(model.nextAfterId, cursor, "不同流的相同游标不能误判为循环")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "103", "104", "105"])
        XCTAssertNil(model.nextAfterId)
        await model.loadMore()
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, 5)
        XCTAssertEqual(try wordbookQuery(harness.requests[2]), ["filter": "favorite", "afterId": cursor, "limit": "50"])
        XCTAssertEqual(try wordbookQuery(harness.requests[3]), ["filter": "paused", "afterId": "0", "limit": "50"])
        XCTAssertEqual(try wordbookQuery(harness.requests[4])["afterId"], cursor)
    }

    func testEmptyPausedPageRetryAndCursorCycleKeepExistingRows() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"]), try notebookCounts(),
            try notebookPage([], next: "a"), MockHTTPResponse(statusCode: 503),
            try notebookPage([], next: "b"), try notebookPage(["102"], next: "a", status: .paused)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(model.nextAfterId, "a")
        await model.loadMore()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.words.map(\.id), ["101"])
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 4, "失败后只允许显式重试，不能滚动触发请求风暴")
        await model.retry()
        XCTAssertEqual(model.nextAfterId, "b")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertEqual(try wordbookQuery(harness.requests[3]), try wordbookQuery(harness.requests[4]))
        XCTAssertEqual(try wordbookQuery(harness.requests[4])["filter"], "paused")
    }

    func testMasteringRemovesWordFromBothSourceTabsAndClosesItsDetail() async throws {
        for filter in [NotebookFilter.favorite, .mistaken] {
            let gate = NotebookResponseGate(expectation(description: "确认掌握后暂扣刷新"))
            defer { gate.release() }
            // 即使后端按标记返回 mastered，客户端也必须排除；不依赖未确认的后端谓词。
            let refreshed = try notebookPage(["101"], version: 8, status: .mastered)
            let script = WordbookResponseScript([
                try notebookPage(["101"]), try notebookCounts(), try notebookStatus(.mastered),
                refreshed, try notebookCounts()
            ])
            let harness = try NetworkTestHarness { request in
                let response = script.handle(request)
                if request.httpMethod == "GET" && response.chunks == refreshed.chunks {
                    gate.wait()
                }
                return response
            }
            let model = NotebookModel(service: notebookTestService(harness))
            if filter == .favorite { await model.refresh() } else { await model.select(filter) }
            let word = try XCTUnwrap(model.words.first)
            model.selectedWord = word
            let saving = Task { await model.perform(.master, word: word) }
            await fulfillment(of: [gate.started], timeout: 2)
            XCTAssertTrue(model.words.isEmpty, "必须在写入确认后移除，不等列表刷新掩盖本地映射错误")
            XCTAssertNil(model.selectedWord)
            XCTAssertTrue(model.isMutating)
            gate.release()
            await saving.value
            XCTAssertTrue(model.words.isEmpty)
            XCTAssertNil(model.mutationError)
            await model.perform(.master, word: word)
            XCTAssertEqual(harness.requests.count, 5)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(harness.requests[2])) as? [String: Any])
            XCTAssertEqual(Set(body.keys), Set(["status", "expectedVersion"]))
            XCTAssertEqual(body["status"] as? String, "mastered")
            XCTAssertEqual(body["expectedVersion"] as? Int64, 7)
        }
    }

    func testUnfavoritePausedWordStaysInVocabAndBookmarkUsesLatestDetailState() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"], status: .paused), try notebookCounts(),
            MockHTTPResponse(statusCode: 204),
            try notebookRows([notebookWordFixture(status: .paused, favorite: false)]), try notebookCounts(),
            MockHTTPResponse(statusCode: 204),
            try notebookPage(["101"], status: .paused), try notebookCounts()
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let word = try XCTUnwrap(model.words.first)
        model.selectedWord = word
        // 详情仍停在原词条时，收藏回包只更新个人状态。两张折叠卡的词条身份和
        // 展示数据不能因替换整行模型而改变，否则用户正在阅读的内容会被换掉。
        let original = word.dictionaryWord
        await model.perform(.unfavorite, word: word)
        let refreshed = try XCTUnwrap(model.selectedWord)
        XCTAssertFalse(refreshed.favorite)
        XCTAssertEqual(refreshed.dictionaryWord.id, original.id)
        XCTAssertEqual(refreshed.dictionaryWord.forms, original.forms)
        XCTAssertEqual(refreshed.dictionaryWord.metadata, original.metadata)
        XCTAssertEqual(model.words.first?.status, .paused, "取消收藏不擅自恢复暂停；暂停词仍归生词")
        await model.perform(.favorite, word: word)
        XCTAssertTrue(try XCTUnwrap(model.selectedWord).favorite)
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "PATCH" }.count, 2)
    }

    func testUnfavoriteActiveWordLeavesVocabButMistakenFlagIsPreserved() async throws {
        for filter in [NotebookFilter.favorite, .mistaken] {
            let script = WordbookResponseScript([
                try notebookPage(["101"]), try notebookCounts(), MockHTTPResponse(statusCode: 204),
                try notebookRows([notebookWordFixture(version: 8, favorite: false)]), try notebookCounts()
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = NotebookModel(service: notebookTestService(harness))
            if filter == .favorite { await model.refresh() } else { await model.select(filter) }
            let word = try XCTUnwrap(model.words.first)
            model.selectedWord = word
            await model.perform(.unfavorite, word: word)
            XCTAssertEqual(model.words.count, filter == .favorite ? 0 : 1)
            if filter == .mistaken {
                XCTAssertTrue(try XCTUnwrap(model.selectedWord).mistaken)
                XCTAssertEqual(model.selectedWord?.version, 8)
            } else { XCTAssertNil(model.selectedWord) }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(harness.requests[2])) as? [String: Any])
            XCTAssertEqual(Set(body.keys), Set(["favorite"]))
        }
    }

    func testConflictRefreshFailureBlocksOldVersionThenExplicitRetryUsesFreshVersion() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"]), try notebookCounts(), MockHTTPResponse(statusCode: 409),
            MockHTTPResponse(statusCode: 503), try notebookCounts(),
            try notebookPage(["101"], version: 20), try notebookCounts(),
            try notebookStatus(.mastered, version: 21), try notebookPage([]), try notebookCounts()
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let stale = try XCTUnwrap(model.words.first)
        await model.perform(.master, word: stale)
        XCTAssertEqual(model.words, [stale])
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canMutate)
        await model.perform(.master, word: stale)
        await model.perform(.unfavorite, word: stale)
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 5)
        await model.retry()
        XCTAssertTrue(model.canMutate)
        XCTAssertEqual(model.words.first?.version, 20)
        await model.perform(.master, word: stale)
        XCTAssertTrue(model.words.isEmpty)
        let writes = harness.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertEqual(writes.count, 2, "冲突后不能自动重放 PUT")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(writes[1])) as? [String: Any])
        XCTAssertEqual(body["expectedVersion"] as? Int64, 20)
    }

    func testDuplicateClicksAndFilterChangesAreBlockedDuringMutation() async throws {
        let gate = NotebookResponseGate(expectation(description: "暂扣掌握写入"))
        defer { gate.release() }
        let script = WordbookResponseScript([
            try notebookPage(["101"]), try notebookCounts(), try notebookStatus(.mastered),
            try notebookPage([]), try notebookCounts()
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if request.httpMethod == "PUT" { gate.wait() }
            return response
        }
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let word = try XCTUnwrap(model.words.first)
        let first = Task { await model.perform(.master, word: word) }
        await fulfillment(of: [gate.started], timeout: 2)
        XCTAssertEqual(model.words, [word], "确认前不乐观删除")
        await model.perform(.master, word: word)
        await model.perform(.unfavorite, word: word)
        await model.select(.mistaken)
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertEqual(model.filter, .favorite)
        gate.release()
        await first.value
        XCTAssertTrue(model.words.isEmpty)
        XCTAssertTrue(model.canMutate)
    }

    func testFilterChangeDiscardsLatePausedSuccessAndFailure() async throws {
        for fails in [false, true] {
            let gate = NotebookResponseGate(expectation(description: "暂扣旧暂停分页"))
            defer { gate.release() }
            let newLoading = expectation(description: "错词请求已开始")
            let harness = try NetworkTestHarness { request in
                if request.url?.path == "/api/v1/me/words/counts" { return try notebookCounts() }
                switch try wordbookQuery(request)["filter"] {
                case "paused":
                    gate.wait()
                    return try (fails ? MockHTTPResponse(statusCode: 500) : notebookPage(["999"], next: "old"))
                case "mistaken": return try notebookPage(["202"], next: "new")
                default: return try notebookPage(["101"])
                }
            }
            let model = NotebookModel(service: notebookTestService(harness))
            await model.refresh()
            // 通过真实触底入口启动旧请求，验证切换筛选后旧成功/失败都不会污染新列表。
            let oldPage = try XCTUnwrap(model.automaticPage)
            let oldLoad = Task { await model.loadAutomatically(oldPage) }
            await fulfillment(of: [gate.started], timeout: 2)
            let subscription = model.$isLoading.sink { loading in
                if loading && model.filter == .mistaken { newLoading.fulfill() }
            }
            let switching = Task { await model.select(.mistaken) }
            await fulfillment(of: [newLoading], timeout: 2)
            gate.release()
            await oldLoad.value
            await switching.value
            subscription.cancel()
            XCTAssertEqual(model.words.map(\.id), ["202"])
            XCTAssertEqual(model.nextAfterId, "new")
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
        }
    }

    func testAutomaticPaginationContinuesEmptyPagesAndChangesSourceAtSameCursor() async throws {
        // 两个来源都可使用 "0"，不能只用游标作为触底任务身份，否则第二个来源不会启动。
        let script = WordbookResponseScript([
            try notebookPage([], next: "empty"), try notebookCounts(),
            try notebookPage([]), try notebookPage(["303"], status: .paused)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let empty = try XCTUnwrap(model.automaticPage)
        await model.loadAutomatically(empty)
        let paused = try XCTUnwrap(model.automaticPage)
        XCTAssertEqual(paused.source, .paused)
        XCTAssertEqual(paused.cursor, "0")
        XCTAssertNotEqual(empty, paused)
        await model.loadAutomatically(paused)
        XCTAssertEqual(model.words.map(\.id), ["303"])
        XCTAssertNil(model.automaticPage)
        await model.loadAutomatically(paused)
        XCTAssertEqual(harness.requests.count, 4, "到底后旧占位行不能再发送请求")
    }

    func testAutomaticFailureRequiresExplicitRetryAndOldFilterTicketIsIgnored() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"], next: "next"), try notebookCounts(),
            MockHTTPResponse(statusCode: 503), try notebookPage(["102"]),
            try notebookPage(["202"], next: "next"), try notebookCounts(), try notebookPage(["203"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let failed = try XCTUnwrap(model.automaticPage)
        await model.loadAutomatically(failed)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.automaticPage)
        // 模拟滚动反复显示同一占位行：失败后绝不能形成自动重试循环。
        for _ in 0..<5 { await model.loadAutomatically(failed) }
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertEqual(model.words.map(\.id), ["101"])
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        let oldFilter = try XCTUnwrap(model.automaticPage)
        await model.select(.mistaken)
        await model.loadAutomatically(oldFilter)
        await model.loadAutomatically(failed)
        XCTAssertEqual(harness.requests.count, 6, "旧筛选回调不能代替用户触发新筛选分页")
        await model.loadAutomatically(try XCTUnwrap(model.automaticPage))
        XCTAssertEqual(model.words.map(\.id), ["202", "203"])
        XCTAssertNil(model.automaticPage)
    }

    func testConcurrentAutomaticAppearancesStartOnlyOneRequest() async throws {
        let gate = NotebookResponseGate(expectation(description: "暂扣触底请求"))
        defer { gate.release() }
        let script = WordbookResponseScript([
            try notebookPage(["101"], next: "next"), try notebookCounts(), try notebookPage(["102"])
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if try wordbookQuery(request)["afterId"] == "next" { gate.wait() }
            return response
        }
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let page = try XCTUnwrap(model.automaticPage)
        let loading = Task { await model.loadAutomatically(page) }
        await fulfillment(of: [gate.started], timeout: 2)
        await model.loadAutomatically(page)
        XCTAssertEqual(harness.requests.count, 3)
        gate.release()
        await loading.value
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
    }

    func testCountsFailureDoesNotPreventUsingRows() async throws {
        let script = WordbookResponseScript([try notebookPage(["101"]), MockHTTPResponse(statusCode: 500)])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        XCTAssertNil(model.counts)
        XCTAssertNotNil(model.countsError)
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertTrue(model.canMutate)
    }
}

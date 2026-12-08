import Foundation
// 并发测试订阅 @Published 的变化来确定请求代次，显式导入 Combine，避免依赖其他模块的间接导入。
import Combine
import XCTest
@testable import EnglishLearning

@MainActor
final class NotebookModelTests: XCTestCase {
    func testOverlappingPagesDeduplicateAndPreserveOpaqueCursor() async throws {
        let cursor = "0009223372036854775806:+/=&下一页"
        let script = WordbookResponseScript([
            try notebookPage(["101", "102", "102"], next: cursor), try notebookCounts(),
            try notebookPage(["102", "103"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.loadIfNeeded()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertEqual(model.nextAfterId, cursor, "短页仍应保留服务端游标")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "102", "103"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        // 已加载和已到底都应幂等，避免 SwiftUI 多次出现时重复请求。
        await model.loadMore()
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertEqual(try wordbookQuery(harness.requests[0]), ["filter": "favorite", "afterId": "0", "limit": "50"])
        XCTAssertEqual(try wordbookQuery(harness.requests[2]), ["filter": "favorite", "afterId": cursor, "limit": "50"])
    }

    func testEmptyPageWithCursorContinuesAndRepeatedCursorStops() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"], next: "a"), try notebookCounts(),
            try notebookPage([], next: "b"), try notebookPage(["102"], next: "a")
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertEqual(model.nextAfterId, "b", "空页不等于到底，应继续使用返回的游标")
        await model.loadMore()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertNil(model.nextAfterId, "已经消费过的游标不能引起无限请求")
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 4)
        XCTAssertEqual(try wordbookQuery(harness.requests[2])["afterId"], "a")
        XCTAssertEqual(try wordbookQuery(harness.requests[3])["afterId"], "b")
    }

    func testFailedPaginationKeepsRowsAndRetriesOriginalCursor() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"], next: "server-cursor"), try notebookCounts(),
            MockHTTPResponse(statusCode: 503), try notebookPage(["101", "102"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let original = model.words
        await model.loadMore()
        XCTAssertEqual(model.words, original)
        XCTAssertEqual(model.nextAfterId, "server-cursor")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 3, "错误后滚动不应反复自动请求")
        // 显式重试必须带失败页的原游标，不能跳页或重新追加首屏。
        await model.retry()
        XCTAssertEqual(model.words.map(\.id), ["101", "102"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 4)
        XCTAssertEqual(try wordbookQuery(harness.requests[2]), try wordbookQuery(harness.requests[3]))
        XCTAssertEqual(try wordbookQuery(harness.requests[3])["afterId"], "server-cursor")
    }

    func testFilterChangeDiscardsOldSuccessAndFailureResponses() async throws {
        // 分别让旧请求成功和失败，防止只保护 words 却让旧 errorMessage 污染新筛选。
        for fails in [false, true] {
            let gate = NotebookResponseGate(expectation(description: "旧收藏分页暂扣"))
            let newGate = NotebookResponseGate(expectation(description: "新错词响应暂扣"))
            defer { gate.release(); newGate.release() }
            let newLoading = expectation(description: "错词筛选已进入新请求代次")
            let oldResponse = try (fails ? MockHTTPResponse(statusCode: 500) : notebookPage(["999"], next: "stale"))
            let harness = try NetworkTestHarness { request in
                if request.url?.path == "/api/v1/me/words/counts" { return try notebookCounts() }
                let query = try wordbookQuery(request)
                if query["afterId"] == "old-next" {
                    gate.wait()
                    return oldResponse
                }
                if query["filter"] == "mistaken" {
                    // 新请求也暂扣，避免网络并行时它先完成，让中间状态断言偶发失败。
                    newGate.wait()
                    return try notebookPage(["202"], next: "new-next")
                }
                return try notebookPage(["101"], next: "old-next")
            }
            let model = NotebookModel(service: notebookTestService(harness))
            await model.refresh()
            let oldPage = Task { await model.loadMore() }
            defer { oldPage.cancel() }
            await fulfillment(of: [gate.started], timeout: 2)
            // isLoading 在新 fetch 内发布，此时 generation 已更换；不靠 sleep 猜测任务执行顺序。
            let subscription = model.$isLoading.sink { loading in
                if loading && model.filter == .mistaken { newLoading.fulfill() }
            }
            defer { subscription.cancel() }
            let switching = Task { await model.select(.mistaken) }
            defer { switching.cancel() }
            await fulfillment(of: [newLoading], timeout: 2)
            XCTAssertTrue(model.words.isEmpty)
            XCTAssertNil(model.nextAfterId)
            XCTAssertFalse(model.hasLoaded)
            gate.release()
            newGate.release()
            await oldPage.value
            await switching.value
            // XCTest 要求显式等待每个已登记的 expectation，即使请求已经完成也不能省略。
            // 放在释放旧响应之后等待，避免串行 URLProtocol 被旧请求挡住而无法启动新请求。
            await fulfillment(of: [newGate.started], timeout: 2)
            XCTAssertEqual(model.filter, .mistaken)
            XCTAssertEqual(model.words.map(\.id), ["202"])
            XCTAssertEqual(model.nextAfterId, "new-next")
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
            XCTAssertTrue(model.hasLoaded)
            XCTAssertEqual(harness.requests.count, 5)
        }
    }

    func testAllFiveActionsApplyConfirmedStateAndRefreshRowsAndAllCounts() async throws {
        let cases: [(NotebookAction, NotebookFilter, NotebookStatus, NotebookStatus, Bool)] = [
            (.pause, .favorite, .active, .paused, true),
            (.master, .paused, .paused, .mastered, false),
            (.resume, .mastered, .mastered, .active, false),
            (.unfavorite, .favorite, .active, .active, false),
            (.clearMistaken, .mistaken, .active, .active, false)
        ]
        for (action, filter, before, after, remains) in cases {
            let gate = NotebookResponseGate(expectation(description: "写入确认后的首屏刷新暂扣"))
            defer { gate.release() }
            let fresh = try notebookPage(remains ? ["101"] : [], next: "fresh-next", version: 8, status: after)
            let isStatus = action == .pause || action == .master || action == .resume
            let writeResponse = try (isStatus ? notebookStatus(after) : MockHTTPResponse(statusCode: 204))
            let script = WordbookResponseScript([
                try notebookPage(["101"], next: "old-next", status: before), try notebookCounts(),
                writeResponse, fresh, try notebookCounts(91, mistaken: 92, paused: 93, mastered: 94)
            ])
            let harness = try NetworkTestHarness { request in
                let response = script.handle(request)
                if request.httpMethod == "PUT" || request.httpMethod == "PATCH" {
                    XCTAssertEqual(request.httpMethod, isStatus ? "PUT" : "PATCH")
                    XCTAssertEqual(request.url?.path, "/api/v1/me/words/101" + (isStatus ? "/status" : ""))
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                    if isStatus {
                        XCTAssertEqual(Set(body.keys), Set(["status", "expectedVersion"]))
                        XCTAssertEqual(body["status"] as? String, after.rawValue)
                        XCTAssertEqual(body["expectedVersion"] as? Int64, 7)
                    } else {
                        let key = action == .unfavorite ? "favorite" : "mistaken"
                        XCTAssertEqual(Set(body.keys), Set([key]))
                        XCTAssertEqual(body[key] as? Bool, false)
                    }
                }
                if request.httpMethod == "GET" && response.chunks == fresh.chunks { gate.wait() }
                return response
            }
            let model = NotebookModel(service: notebookTestService(harness))
            if filter == .favorite { await model.refresh() } else { await model.select(filter) }
            let word = try XCTUnwrap(model.words.first)
            let mutation = Task { await model.perform(action, word: word) }
            defer { mutation.cancel() }
            await fulfillment(of: [gate.started], timeout: 2)
            // GET 尚未返回时检查本地确认结果，避免后面的权威刷新掩盖状态更新或移除错误。
            XCTAssertEqual(model.words.map(\.id), remains ? ["101"] : [])
            if remains {
                XCTAssertEqual(model.words.first?.status, after)
                XCTAssertEqual(model.words.first?.version, 8)
            }
            XCTAssertTrue(model.isMutating)
            XCTAssertTrue(model.requiresRefresh)
            XCTAssertNotNil(model.notice)
            gate.release()
            await mutation.value
            XCTAssertEqual(model.nextAfterId, "fresh-next")
            XCTAssertEqual(model.counts?.favorite, 91)
            XCTAssertEqual(model.counts?.mistaken, 92)
            XCTAssertEqual(model.counts?.paused, 93)
            XCTAssertEqual(model.counts?.mastered, 94)
            XCTAssertFalse(model.isMutating)
            XCTAssertFalse(model.requiresRefresh)
            XCTAssertNil(model.mutationError)
            XCTAssertNil(model.errorMessage)
            await model.perform(action, word: word)
            XCTAssertEqual(harness.requests.count, 5, "已不可用的同一操作不能再次写入")
            XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", isStatus ? "PUT" : "PATCH", "GET", "GET"])
            XCTAssertEqual(harness.requests.map { $0.url?.path }, [
                "/api/v1/me/words", "/api/v1/me/words/counts",
                "/api/v1/me/words/101" + (isStatus ? "/status" : ""),
                "/api/v1/me/words", "/api/v1/me/words/counts"
            ])
            XCTAssertEqual(try wordbookQuery(harness.requests[3]), ["filter": filter.rawValue, "afterId": "0", "limit": "50"])
        }
    }

    func testConflictRefreshesVersionAndRetryIgnoresStaleMenuCopy() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"]), try notebookCounts(), MockHTTPResponse(statusCode: 409),
            try notebookPage(["101"], version: 12), try notebookCounts(15),
            try notebookStatus(.paused, version: 13), try notebookPage(["101"], version: 13, status: .paused),
            try notebookCounts(16)
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if request.httpMethod == "PUT" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(body["expectedVersion"] as? Int64, response.statusCode == 409 ? 7 : 12)
                XCTAssertEqual(body["status"] as? String, "paused")
            }
            return response
        }
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let menuCopy = try XCTUnwrap(model.words.first)
        await model.perform(.pause, word: menuCopy)
        XCTAssertEqual(model.words.first?.version, 12)
        XCTAssertEqual(model.words.first?.status, .active)
        XCTAssertNotNil(model.mutationError)
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertTrue(model.canMutate)
        XCTAssertEqual(harness.requests.count, 5, "冲突只刷新，不应自动重放写入")
        // 第二次仍传菜单捕获的 version=7，模型必须按 ID 找到刷新后的 version=12。
        await model.perform(.pause, word: menuCopy)
        XCTAssertEqual(model.words.first?.version, 13)
        XCTAssertEqual(model.words.first?.status, .paused)
        XCTAssertNil(model.mutationError)
        XCTAssertNotNil(model.notice)
        XCTAssertEqual(model.counts?.favorite, 16)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "PUT", "GET", "GET", "PUT", "GET", "GET"])
    }

    func testFailedConflictRefreshBlocksOldVersionUntilSuccessfulExplicitRetry() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"], next: "old-next"), try notebookCounts(),
            MockHTTPResponse(statusCode: 409), MockHTTPResponse(statusCode: 503), try notebookCounts(15),
            try notebookPage(["101"], version: 20), try notebookCounts(16),
            try notebookStatus(.mastered, version: 21), try notebookPage(["101"], version: 21, status: .mastered),
            try notebookCounts(17)
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if request.httpMethod == "PUT" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(body["expectedVersion"] as? Int64, response.statusCode == 409 ? 7 : 20)
            }
            return response
        }
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let oldWord = try XCTUnwrap(model.words.first)
        await model.perform(.master, word: oldWord)
        XCTAssertEqual(model.words, [oldWord], "无法确认新状态时应保留原行供用户查看")
        XCTAssertNotNil(model.mutationError)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canMutate)
        // 不仅相同 PUT，连标记 PATCH 和旧游标翻页也必须阻止，直到首屏恢复成功。
        await model.perform(.master, word: oldWord)
        await model.perform(.unfavorite, word: oldWord)
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 5)
        XCTAssertEqual(model.counts?.favorite, 15, "列表刷新失败仍应刷新独立计数")
        await model.retry()
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.words.first?.version, 20)
        XCTAssertEqual(try wordbookQuery(harness.requests[5])["afterId"], "0")
        await model.perform(.master, word: oldWord)
        XCTAssertEqual(model.words.first?.version, 21)
        XCTAssertEqual(model.words.first?.status, .mastered)
        XCTAssertEqual(harness.requests.count, 10)
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "PUT" }.count, 2)
    }

    func testDuplicateClicksAndFilterChangesAreBlockedWhileMutationIsInFlight() async throws {
        let gate = NotebookResponseGate(expectation(description: "PUT 暂扣，模拟用户连续点击"))
        defer { gate.release() }
        let script = WordbookResponseScript([
            try notebookPage(["101"], next: "next"), try notebookCounts(), try notebookStatus(.paused),
            try notebookPage(["101"], version: 8, status: .paused), try notebookCounts()
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if request.httpMethod == "PUT" { gate.wait() }
            return response
        }
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        let word = try XCTUnwrap(model.words.first)
        let first = Task { await model.perform(.pause, word: word) }
        defer { first.cancel() }
        await fulfillment(of: [gate.started], timeout: 2)
        XCTAssertTrue(model.isMutating)
        XCTAssertEqual(model.mutatingWordId, word.id)
        XCTAssertFalse(model.canMutate)
        XCTAssertEqual(model.words, [word], "服务器尚未确认时不能乐观改状态")
        await model.perform(.pause, word: word)
        await model.perform(.unfavorite, word: word)
        await model.select(.mistaken)
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertEqual(model.filter, .favorite)
        gate.release()
        await first.value
        XCTAssertEqual(model.words.first?.status, .paused)
        XCTAssertEqual(model.words.first?.version, 8)
        XCTAssertFalse(model.isMutating)
        XCTAssertTrue(model.canMutate)
        XCTAssertEqual(harness.requests.count, 5)
    }

    func testCountsFailureDoesNotZeroBadgesOrPreventUsingLoadedRows() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"]), try notebookCounts(), MockHTTPResponse(statusCode: 500), try notebookCounts(99)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = NotebookModel(service: notebookTestService(harness))
        await model.refresh()
        XCTAssertEqual(model.counts?.favorite, 11)
        await model.refreshCounts()
        // nil 表示计数未知，与真实的 0 不同；计数失败不应禁用已加载列表的操作。
        XCTAssertNil(model.counts)
        XCTAssertNotNil(model.countsError)
        XCTAssertEqual(model.words.map(\.id), ["101"])
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.canMutate)
        XCTAssertFalse(model.isLoadingCounts)
        await model.refreshCounts()
        XCTAssertEqual(model.counts?.favorite, 99)
        XCTAssertNil(model.countsError)
        XCTAssertFalse(model.isLoadingCounts)
        XCTAssertEqual(harness.requests.count, 4)
    }
}

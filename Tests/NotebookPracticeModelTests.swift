import Foundation
import Combine
import XCTest
@testable import EnglishLearning

@MainActor
final class NotebookPracticeModelTests: XCTestCase {
    func testBatchEntryUsesWholeCategoryIndependentOfLoadedListAndSupportsOnlyTwoSources() async throws {
        // 列表只读取首屏。练习独立从 0 起步，再拿后续页，证明批量入口不会被已显示行数截断。
        let cursor = "0009223372036854775806:+/=&下一页"
        let script = WordbookResponseScript([
            try notebookPage(["101"], next: cursor), try notebookCounts(),
            try notebookPage(["101"], next: cursor), try notebookPage(["101", "102"]),
            try notebookRows([notebookWordFixture("102", status: .paused),
                              notebookWordFixture("103", status: .paused, favorite: false)]),
            try notebookPage(["201"])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = notebookTestService(harness)
        let list = NotebookModel(service: service)
        await list.refresh()
        let model = NotebookPracticeModel(source: list.filter, service: service)
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.good)
        await model.loadMore()
        XCTAssertEqual(model.queue.map(\.id), ["102"])
        model.flip()
        await model.rate(.good)
        await model.loadMore()
        XCTAssertEqual(model.queue.map(\.id), ["103"], "已完成的收藏与暂停交集词不能重复出牌")
        XCTAssertFalse(try XCTUnwrap(model.currentWord).favorite)
        model.flip()
        await model.rate(.good)
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 3)
        XCTAssertEqual(model.totalCount, 3)
        XCTAssertEqual(list.words.map(\.id), ["101"])
        XCTAssertEqual(try wordbookQuery(harness.requests[2])["afterId"], "0")
        XCTAssertEqual(try wordbookQuery(harness.requests[3])["afterId"], cursor)
        XCTAssertEqual(try wordbookQuery(harness.requests[4])["filter"], "paused")
        await model.restart(source: .mastered)
        XCTAssertTrue(model.isComplete, "已掌握页签没有批量练习来源")
        await model.restart(source: .mistaken)
        XCTAssertEqual(model.currentWord?.id, "201")
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertEqual(model.totalCount, 1)
        XCTAssertEqual(model.source, .mistaken)
        let fallback = NotebookPracticeModel(source: .mastered, service: service)
        XCTAssertEqual(fallback.source, .favorite)
    }

    func testBatchQueueContinuesBeyondFiftyWords() async throws {
        // 用真实页容量验证整类入口：完成第一批 50 张之后，还必须能读到第 51 张。
        for source in [NotebookFilter.favorite, .mistaken] {
            let firstIDs = (1...50).map(String.init)
            let script = WordbookResponseScript([
                try notebookPage(firstIDs, next: "server-page-2"), try notebookPage(["50", "51"]),
                try notebookPage([])
            ])
            let harness = try NetworkTestHarness { request in
                try notebookAssertPracticeRequest(request)
                return script.handle(request)
            }
            let model = NotebookPracticeModel(source: source, service: notebookTestService(harness))
            await model.loadIfNeeded()
            for _ in firstIDs {
                model.flip()
                await model.rate(.good)
            }
            XCTAssertEqual(model.completedCount, 50)
            XCTAssertFalse(model.isComplete)
            await model.loadMore()
            XCTAssertEqual(model.queue.map(\.id), ["51"])
            XCTAssertEqual(model.totalCount, 51)
            model.flip()
            await model.rate(.good)
            if source == .favorite { await model.loadMore() }
            XCTAssertTrue(model.isComplete)
            XCTAssertEqual(model.completedCount, 51)
            XCTAssertEqual(try wordbookQuery(harness.requests[1])["afterId"], "server-page-2")
        }
    }

    func testEmptyAndOverlappingPagesRetryOriginalCursorAndStopCycle() async throws {
        let script = WordbookResponseScript([
            try notebookPage([], next: "a"), MockHTTPResponse(statusCode: 503),
            try notebookPage([], next: "b"), try notebookPage(["101", "101"], next: "a")
        ])
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            return script.handle(request)
        }
        let model = NotebookPracticeModel(source: .mistaken, service: notebookTestService(harness))
        let initialPage = model.pageID
        await model.loadIfNeeded()
        XCTAssertNotEqual(model.pageID, initialPage, "空页也必须触发视图继续加载")
        XCTAssertFalse(model.isComplete)
        await model.loadMore()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.nextAfterId, "a")
        let failedPage = model.pageID
        await model.loadMore()
        XCTAssertNotEqual(model.pageID, failedPage)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.nextAfterId, "b")
        await model.loadMore()
        XCTAssertEqual(model.queue.map(\.id), ["101"])
        XCTAssertNil(model.nextAfterId)
        model.flip()
        await model.rate(.good)
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(try harness.requests.map { try wordbookQuery($0)["afterId"] }, ["0", "a", "a", "b"])
    }

    func testOtherThreeRatingsKeepFlagsAndSchedulingWithoutNetworkWrites() async throws {
        let ids = ["101", "102", "103", "104", "105"]
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            return try notebookPage(ids)
        }
        let model = NotebookPracticeModel(source: .mistaken, service: notebookTestService(harness))
        await model.loadIfNeeded()
        let originals = Dictionary(uniqueKeysWithValues: model.queue.map { ($0.id, $0) })
        func assertUnchanged() throws {
            for word in model.queue {
                let original = try XCTUnwrap(originals[word.id])
                XCTAssertEqual(word, original, "原分类标记、版本和到期时间均不变")
                XCTAssertEqual(word.studyCard.version, original.version)
                XCTAssertEqual(word.studyCard.dueAt, original.dueAt)
            }
        }
        await model.rate(.good)
        XCTAssertEqual(model.queue.map(\.id), ids, "未翻面不能评分")
        XCTAssertEqual(model.intervalText(for: .again), "立即重练")
        XCTAssertEqual(model.intervalText(for: .hard), "3 张后重练")
        XCTAssertEqual(model.intervalText(for: .good), "本轮不再重复")
        XCTAssertEqual(model.intervalText(for: .easy), "移入已掌握")
        let first = model.presentationID
        model.flip()
        await model.rate(.again)
        XCTAssertEqual(model.queue.map(\.id), ids)
        XCTAssertNotEqual(model.presentationID, first)
        XCTAssertFalse(model.isFlipped)
        try assertUnchanged()
        model.flip()
        await model.rate(.hard)
        XCTAssertEqual(model.queue.map(\.id), ["102", "103", "104", "101", "105"])
        try assertUnchanged()
        for id in ["102", "103", "104", "101", "105"] {
            XCTAssertEqual(model.currentWord?.id, id)
            model.flip()
            await model.rate(.good)
            // 连点第二个评分不能越过新卡片的翻面保护。
            await model.rate(.easy)
            try assertUnchanged()
        }
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 5)
        XCTAssertEqual(harness.requests.count, 1)
        await model.restart(source: .mistaken)
        XCTAssertEqual(model.queue.map(\.id), ids, "良好只结束本轮，下轮仍属于原类")
        XCTAssertEqual(model.completedCount, 0)
    }

    func testEasyConfirmsMasteryThenRemovesFromBothListsAndNextRoundWithoutReviewRequest() async throws {
        for source in [NotebookFilter.favorite, .mistaken] {
            let gate = NotebookResponseGate(expectation(description: "轻松写入未确认"))
            defer { gate.release() }
            let script = WordbookResponseScript([
                try notebookPage(["101"]), try notebookStatus(.mastered),
                try notebookPage(["101"], version: 8, status: .mastered),
                try notebookPage(["101"], version: 8, status: .mastered), try notebookCounts()
            ])
            let harness = try NetworkTestHarness { request in
                let response = script.handle(request)
                if request.httpMethod == "PUT" {
                    XCTAssertEqual(request.url?.path, "/api/v1/me/words/101/status")
                    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                    XCTAssertEqual(Set(body.keys), Set(["status", "expectedVersion"]))
                    XCTAssertEqual(body["status"] as? String, "mastered")
                    XCTAssertEqual(body["expectedVersion"] as? Int64, 7)
                    gate.wait()
                }
                return response
            }
            let service = notebookTestService(harness)
            let model = NotebookPracticeModel(source: source, service: service)
            await model.loadIfNeeded()
            let word = try XCTUnwrap(model.currentWord)
            model.flip()
            let rating = Task { await model.rate(.easy) }
            await fulfillment(of: [gate.started], timeout: 2)
            XCTAssertTrue(model.isSaving)
            XCTAssertFalse(model.canRate)
            XCTAssertEqual(model.currentWord, word, "写入确认前保留卡片及原排期")
            XCTAssertEqual(model.completedCount, 0)
            await model.rate(.easy)
            await model.rate(.good)
            await model.restart(source: source == .favorite ? .mistaken : .favorite)
            await model.loadMore()
            XCTAssertEqual(harness.requests.count, 2)
            XCTAssertEqual(model.source, source)
            gate.release()
            await rating.value
            XCTAssertTrue(model.queue.isEmpty)
            XCTAssertEqual(model.completedCount, 1)
            XCTAssertFalse(model.isSaving)
            XCTAssertNil(model.masteryError)
            await model.restart(source: source)
            XCTAssertTrue(model.queue.isEmpty, "后端仍返回收藏/错词标记时，掌握状态也应将其排除")
            let list = NotebookModel(service: service)
            if source == .favorite { await list.refresh() } else { await list.select(source) }
            XCTAssertTrue(list.words.isEmpty)
            XCTAssertEqual(harness.requests.filter { $0.httpMethod != "GET" }.count, 1)
            XCTAssertTrue(harness.requests.allSatisfy { $0.url?.path.hasPrefix("/api/v1/me/words") == true })
        }
    }

    func testEasyFailureConflictAndInvalidReceiptPreserveCardAndRequireFreshRound() async throws {
        let failures = [MockHTTPResponse(statusCode: 409), MockHTTPResponse(statusCode: 503),
                        try notebookStatus(.active), try notebookStatus(.mastered, wordId: "999")]
        for failure in failures {
            let script = WordbookResponseScript([
                try notebookPage(["101"]), failure, try notebookPage(["101"], version: 12), try notebookStatus(.mastered, version: 13)
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = NotebookPracticeModel(source: .mistaken, service: notebookTestService(harness))
            await model.loadIfNeeded()
            let old = try XCTUnwrap(model.currentWord)
            model.flip()
            await model.rate(.easy)
            XCTAssertEqual(model.currentWord, old)
            XCTAssertEqual(model.completedCount, 0)
            XCTAssertNotNil(model.masteryError)
            XCTAssertFalse(model.canRate)
            await model.rate(.easy)
            await model.rate(.good)
            await model.loadMore()
            XCTAssertEqual(harness.requests.count, 2, "不确认的写入禁止静默重试或跳卡")
            await model.restart(source: .mistaken)
            XCTAssertNil(model.masteryError)
            XCTAssertEqual(model.currentWord?.version, 12)
            model.flip()
            await model.rate(.easy)
            XCTAssertTrue(model.isComplete)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(harness.requests[3])) as? [String: Any])
            XCTAssertEqual(body["expectedVersion"] as? Int64, 12)
        }
    }

    func testLeavingDuringEasyDiscardsLateReceiptAndDoesNotCompleteCard() async throws {
        let gate = NotebookResponseGate(expectation(description: "退出前暂扣状态回执"))
        defer { gate.release() }
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "PUT" { gate.wait(); return try notebookStatus(.mastered) }
            return try notebookPage(["101"])
        }
        let model = NotebookPracticeModel(source: .mistaken, service: notebookTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        let rating = Task { await model.rate(.easy) }
        await fulfillment(of: [gate.started], timeout: 2)
        model.cancel()
        gate.release()
        await rating.value
        XCTAssertEqual(model.currentWord?.id, "101")
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertNotNil(model.masteryError)
        XCTAssertFalse(model.isSaving)
    }

    func testSourceSwitchDiscardsLateFavoriteResponse() async throws {
        let gate = NotebookResponseGate(expectation(description: "暂扣生词首屏"))
        defer { gate.release() }
        let switchingStarted = expectation(description: "错词切源开始")
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            if try wordbookQuery(request)["filter"] == "favorite" {
                gate.wait()
                return try notebookPage(["101"], next: "old")
            }
            return try notebookPage(["202"])
        }
        let model = NotebookPracticeModel(source: .favorite, service: notebookTestService(harness))
        let oldLoad = Task { await model.loadIfNeeded() }
        await fulfillment(of: [gate.started], timeout: 2)
        let subscription = model.$isLoading.sink { loading in
            if loading && model.source == .mistaken { switchingStarted.fulfill() }
        }
        let switching = Task { await model.restart(source: .mistaken) }
        await fulfillment(of: [switchingStarted], timeout: 2)
        gate.release()
        await oldLoad.value
        await switching.value
        subscription.cancel()
        XCTAssertEqual(model.queue.map(\.id), ["202"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertNil(model.errorMessage)
    }

    func testAccountChangeRejectsOldReadAndMasteryWrite() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let gate = NotebookResponseGate(expectation(description: "暂扣旧账号练习响应"))
        defer { gate.release() }
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer account-a" {
                gate.wait()
                return try notebookPage(["101"])
            }
            return try notebookPage(["202"])
        }
        let client = wordbookTestClient(harness, context: context, store: store)
        let old = NotebookPracticeModel(source: .favorite, service: NotebookService(client: client))
        let loading = Task { await old.loadIfNeeded() }
        await fulfillment(of: [gate.started], timeout: 2)
        await store.setToken("account-b")
        context.advance()
        gate.release()
        await loading.value
        XCTAssertTrue(old.queue.isEmpty)
        await old.restart(source: .mistaken)
        XCTAssertEqual(harness.requests.count, 1)
        let current = NotebookPracticeModel(source: .mistaken, service: NotebookService(client: client))
        await current.loadIfNeeded()
        XCTAssertEqual(current.currentWord?.id, "202")
        await store.setToken("account-c")
        context.advance()
        current.flip()
        await current.rate(.easy)
        XCTAssertEqual(harness.requests.count, 2, "旧模型不能借用新账号发送掌握写入")
        XCTAssertEqual(current.completedCount, 0)
        XCTAssertNotNil(current.masteryError)
    }
}

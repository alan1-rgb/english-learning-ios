import Foundation
// 通过发布器确认切源已开始，不使用固定等待时间猜测异步任务的执行顺序。
import Combine
import XCTest
@testable import EnglishLearning

@MainActor
final class NotebookPracticeModelTests: XCTestCase {
    func testFavoriteAndMistakenSourceSwitchResetsRoundAndRejectsUnsupportedSources() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101", "102"], next: "favorite-next"),
            try notebookPage(["201"]), try notebookPage(["301"])
        ])
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            return script.handle(request)
        }
        // 暂停和掌握不是自由练习来源；构造时回退收藏，已有练习则忽略这些切源请求。
        let model = NotebookPracticeModel(source: .paused, service: notebookTestService(harness))
        XCTAssertEqual(model.source, .favorite)
        await model.loadIfNeeded()
        model.flip()
        model.rate(.good)
        model.flip()
        let oldPresentation = model.presentationID
        await model.restart(source: .mistaken)
        XCTAssertEqual(model.source, .mistaken)
        XCTAssertEqual(model.queue.map(\.id), ["201"])
        XCTAssertEqual(model.totalCount, 1)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertFalse(model.isFlipped)
        XCTAssertNotEqual(model.presentationID, oldPresentation)
        XCTAssertNil(model.nextAfterId)
        for unsupported in [NotebookFilter.paused, .mastered] {
            await model.restart(source: unsupported)
            XCTAssertEqual(model.source, .mistaken)
            XCTAssertEqual(model.queue.map(\.id), ["201"])
        }
        XCTAssertEqual(harness.requests.count, 2)
        await model.restart(source: .favorite)
        XCTAssertEqual(model.source, .favorite)
        XCTAssertEqual(model.queue.map(\.id), ["301"])
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertEqual(try harness.requests.map { try wordbookQuery($0)["filter"] }, ["favorite", "mistaken", "favorite"])
        for request in harness.requests {
            XCTAssertEqual(try wordbookQuery(request)["afterId"], "0", "每次切源从首屏开始")
        }
    }

    func testOverlappingPracticePagesNeverReintroduceAlreadyCompletedWords() async throws {
        let cursor = "0009223372036854775806:+/=&下一页"
        let script = WordbookResponseScript([
            try notebookPage(["101", "101", "102"], next: cursor),
            try notebookPage(["101", "102", "103", "103"])
        ])
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            return script.handle(request)
        }
        let model = NotebookPracticeModel(source: .favorite, service: notebookTestService(harness))
        await model.loadIfNeeded()
        XCTAssertEqual(model.queue.map(\.id), ["101", "102"])
        XCTAssertEqual(model.totalCount, 2)
        model.flip()
        model.rate(.good)
        XCTAssertEqual(model.queue.map(\.id), ["102"])
        XCTAssertEqual(model.completedCount, 1)
        // 去重集合必须包含已完成的 101，不能仅针对仍在队列中的词去重。
        await model.loadMore()
        XCTAssertEqual(model.queue.map(\.id), ["102", "103"])
        XCTAssertEqual(model.totalCount, 3)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertNil(model.nextAfterId)
        XCTAssertFalse(model.isComplete)
        await model.loadMore()
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, 2)
        XCTAssertEqual(try wordbookQuery(harness.requests[1]), ["filter": "favorite", "afterId": cursor, "limit": "50"])
    }

    func testEmptyPracticePagesKeepCursorAndFailedPageRetriesSameCursor() async throws {
        let script = WordbookResponseScript([
            try notebookPage([], next: "a"), MockHTTPResponse(statusCode: 503),
            try notebookPage([], next: "b"), try notebookPage(["101"], next: "b")
        ])
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            return script.handle(request)
        }
        let model = NotebookPracticeModel(source: .mistaken, service: notebookTestService(harness))
        await model.loadIfNeeded()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertFalse(model.isComplete, "空队列但尚有游标时不能宣告整轮完成")
        XCTAssertEqual(model.nextAfterId, "a")
        await model.loadMore()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.nextAfterId, "a")
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.isComplete)
        // 练习模型以 loadMore 显式重试；失败不能提前消费游标或污染去重集合。
        await model.loadMore()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.nextAfterId, "b")
        XCTAssertFalse(model.isComplete)
        await model.loadMore()
        XCTAssertEqual(model.queue.map(\.id), ["101"])
        XCTAssertEqual(model.totalCount, 1)
        XCTAssertNil(model.nextAfterId, "服务端重复已经请求过的游标时应停止分页")
        model.flip()
        model.rate(.easy)
        XCTAssertTrue(model.isComplete)
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, 4)
        XCTAssertEqual(try harness.requests.map { try wordbookQuery($0)["afterId"] }, ["0", "a", "a", "b"])
    }

    func testFlipFourRatingsCompletionAndRestartNeverChangeSchedulingOrWriteNetwork() async throws {
        let ids = ["101", "102", "103", "104", "105"]
        let script = WordbookResponseScript([try notebookPage(ids), try notebookPage(ids)])
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            return script.handle(request)
        }
        let model = NotebookPracticeModel(source: .favorite, service: notebookTestService(harness))
        await model.loadIfNeeded()
        let originals = Dictionary(uniqueKeysWithValues: model.queue.map { ($0.id, $0) })
        // 每次重排后逐词比较完整值，并单独检查卡片适配，避免练习修改正式排期元数据。
        func assertUnchangedScheduling() throws {
            for word in model.queue {
                let original = try XCTUnwrap(originals[word.id])
                XCTAssertEqual(word, original)
                XCTAssertEqual(word.studyCard.version, original.version)
                XCTAssertEqual(word.studyCard.dueAt, original.dueAt)
            }
        }
        XCTAssertFalse(model.canRate)
        model.rate(.good)
        XCTAssertEqual(model.queue.map(\.id), ids, "未翻面不能评分")
        XCTAssertEqual(model.intervalText(for: .again), "立即重练")
        XCTAssertEqual(model.intervalText(for: .hard), "3 张后重练")
        XCTAssertEqual(model.intervalText(for: .good), "本轮不再重复")
        XCTAssertEqual(model.intervalText(for: .easy), "本轮不再重复")
        model.flip()
        XCTAssertTrue(model.canRate)
        let firstPresentation = model.presentationID
        model.rate(.again)
        XCTAssertEqual(model.queue.map(\.id), ids)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertFalse(model.isFlipped)
        XCTAssertNotEqual(model.presentationID, firstPresentation)
        try assertUnchangedScheduling()
        model.flip()
        model.rate(.hard)
        XCTAssertEqual(model.queue.map(\.id), ["102", "103", "104", "101", "105"])
        XCTAssertEqual(model.completedCount, 0)
        try assertUnchangedScheduling()
        model.flip()
        model.rate(.good)
        XCTAssertEqual(model.queue.map(\.id), ["103", "104", "101", "105"])
        XCTAssertEqual(model.completedCount, 1)
        try assertUnchangedScheduling()
        model.flip()
        model.rate(.easy)
        XCTAssertEqual(model.queue.map(\.id), ["104", "101", "105"])
        XCTAssertEqual(model.completedCount, 2)
        try assertUnchangedScheduling()
        for expectedID in ["104", "101", "105"] {
            XCTAssertEqual(model.currentWord?.id, expectedID)
            model.flip()
            model.rate(.good)
        }
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 5)
        XCTAssertEqual(model.totalCount, 5)
        XCTAssertNil(model.currentWord)
        XCTAssertFalse(model.canRate)
        XCTAssertEqual(harness.requests.count, 1, "翻面和四种评级只能操作本地队列")
        let finishedPresentation = model.presentationID
        await model.restart(source: .favorite)
        XCTAssertEqual(model.queue.map(\.id), ids)
        XCTAssertEqual(model.totalCount, 5)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertFalse(model.isComplete)
        XCTAssertFalse(model.isFlipped)
        XCTAssertNotEqual(model.presentationID, finishedPresentation)
        try assertUnchangedScheduling()
        XCTAssertEqual(harness.requests.count, 2)
        for request in harness.requests {
            XCTAssertEqual(try wordbookQuery(request)["afterId"], "0")
        }
    }

    func testSingleCardAgainHardAndDuplicateRatingsRequireFreshFlip() async throws {
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            return try notebookPage(["101"])
        }
        let model = NotebookPracticeModel(source: .favorite, service: notebookTestService(harness))
        await model.loadIfNeeded()
        let original = try XCTUnwrap(model.currentWord)
        XCTAssertEqual(model.intervalText(for: .hard), "立即重练")
        // 单卡重复时 ID 不变，但展示身份必须变化；紧随其后的第二次点击不能完成这张新卡。
        for rating in [StudyRating.again, .hard] {
            let previous = model.presentationID
            model.flip()
            model.rate(rating)
            XCTAssertEqual(model.currentWord, original)
            XCTAssertNotEqual(model.presentationID, previous)
            XCTAssertFalse(model.isFlipped)
            XCTAssertFalse(model.canRate)
            model.rate(.easy)
            XCTAssertEqual(model.queue, [original])
            XCTAssertEqual(model.completedCount, 0)
            XCTAssertEqual(model.currentWord?.studyCard.version, original.version)
            XCTAssertEqual(model.currentWord?.studyCard.dueAt, original.dueAt)
        }
        model.flip()
        model.flip()
        XCTAssertFalse(model.canRate, "翻回正面后也要禁止评分")
        model.flip()
        model.rate(.good)
        model.rate(.easy)
        model.flip()
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertFalse(model.isFlipped)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testSourceSwitchDiscardsLateFavoriteResponseWithoutRestoringOldQueue() async throws {
        let gate = NotebookResponseGate(expectation(description: "收藏练习响应暂扣"))
        let newGate = NotebookResponseGate(expectation(description: "错词练习响应暂扣"))
        defer { gate.release(); newGate.release() }
        let newLoading = expectation(description: "错词练习的新代次开始加载")
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            if try wordbookQuery(request)["filter"] == "favorite" {
                gate.wait()
                return try notebookPage(["101"], next: "old-next")
            }
            // 新旧响应都由测试放行，中间的清空状态不受网络回调并发程度影响。
            newGate.wait()
            return try notebookPage(["202"])
        }
        let model = NotebookPracticeModel(source: .favorite, service: notebookTestService(harness))
        let oldLoad = Task { await model.loadIfNeeded() }
        defer { oldLoad.cancel() }
        await fulfillment(of: [gate.started], timeout: 2)
        let subscription = model.$isLoading.sink { loading in
            if loading && model.source == .mistaken { newLoading.fulfill() }
        }
        defer { subscription.cancel() }
        let switching = Task { await model.restart(source: .mistaken) }
        defer { switching.cancel() }
        await fulfillment(of: [newLoading], timeout: 2)
        // 到达新 loadMore 才放行旧 HTTP 200，覆盖“成功但已过期”，而不仅是请求取消。
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.canRate)
        gate.release()
        newGate.release()
        await oldLoad.value
        await switching.value
        // 新响应的启动信号也必须交给 XCTest 等待，不能只等待模型的 isLoading 信号。
        // 先释放两个响应再等待，兼容 URLProtocol 串行执行回调的情况，避免互相阻塞。
        await fulfillment(of: [newGate.started], timeout: 2)
        XCTAssertEqual(model.source, .mistaken)
        XCTAssertEqual(model.queue.map(\.id), ["202"])
        XCTAssertEqual(model.totalCount, 1)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertNil(model.nextAfterId)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testAccountChangeDiscardsInFlightPracticeResponseAndOldModelCannotBorrowNewToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let gate = NotebookResponseGate(expectation(description: "旧账号练习响应暂扣"))
        defer { gate.release() }
        let harness = try NetworkTestHarness { request in
            try notebookAssertPracticeRequest(request)
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer account-a" {
                gate.wait()
                return try notebookPage(["101"])
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try notebookPage(["202"])
        }
        let client = wordbookTestClient(harness, context: context, store: store)
        let oldModel = NotebookPracticeModel(source: .favorite, service: NotebookService(client: client))
        let loading = Task { await oldModel.loadIfNeeded() }
        defer { loading.cancel() }
        await fulfillment(of: [gate.started], timeout: 2)
        await store.setToken("account-b")
        context.advance()
        // 请求已带旧 token 发出，换账号后才收到成功响应；该响应也必须在 APIClient 层丢弃。
        gate.release()
        await loading.value
        XCTAssertTrue(oldModel.queue.isEmpty)
        XCTAssertFalse(oldModel.hasLoaded)
        XCTAssertNil(oldModel.errorMessage)
        XCTAssertFalse(oldModel.isLoading)
        await oldModel.restart(source: .mistaken)
        XCTAssertTrue(oldModel.queue.isEmpty)
        XCTAssertEqual(harness.requests.count, 1, "旧模型不能使用账号 B 的凭据重新加载")
        let newModel = NotebookPracticeModel(source: .mistaken, service: NotebookService(client: client))
        await newModel.loadIfNeeded()
        XCTAssertEqual(newModel.queue.map(\.id), ["202"])
        XCTAssertEqual(newModel.currentWord?.version, 7)
        XCTAssertEqual(newModel.currentWord?.dueAt, "2026-12-09T10:30:00Z")
        XCTAssertEqual(harness.requests.count, 2)
    }
}

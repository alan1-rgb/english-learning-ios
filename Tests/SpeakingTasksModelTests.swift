import Foundation
import XCTest
@testable import EnglishLearning

/// 列表和历史使用真实服务配合 mock 网络，验证最终页面数据，而不是重复实现合并算法。
@MainActor
final class SpeakingTasksModelTests: XCTestCase {
    func testGroupsInServerOrderAndMergesCountsAndLatestRatingByTaskID() async throws {
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([
                speakingTaskJSON("work-update", category: "职场", title: "同名任务"),
                speakingTaskJSON("daily-cafe", title: "同名任务"),
                speakingTaskJSON("work-clarify", category: "职场"),
                speakingTaskJSON("daily-new")
            ]),
            try speakingTasksJSON([
                speakingCompletionJSON("303", taskId: "work-update", rating: 4),
                speakingCompletionJSON("300", rating: 1, createdAt: "2026-12-05T10:00:00Z"),
                speakingCompletionJSON("302", rating: 5, createdAt: "2026-12-06T10:00:00.5Z"),
                speakingCompletionJSON("301", rating: 2),
                speakingCompletionJSON("302", rating: 5, createdAt: "2026-12-06T10:00:00.5Z"),
                speakingCompletionJSON("304", taskId: "removed-task", rating: 3)
            ])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        await model.refresh()
        XCTAssertTrue(model.hasLoadedTasks)
        XCTAssertTrue(model.hasLoadedHistory)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.isLoadingHistory)
        XCTAssertNil(model.tasksError)
        XCTAssertNil(model.historyError)
        XCTAssertEqual(model.categories.map(\.name), ["职场", "生活"])
        XCTAssertEqual(model.categories.map { $0.tasks.map(\.id) }, [["work-update", "work-clarify"], ["daily-cafe", "daily-new"]])
        XCTAssertEqual(model.categories[0].tasks[0].completionCount, 1)
        XCTAssertEqual(model.categories[0].tasks[0].ratingText, "最近自评：4/5")
        XCTAssertEqual(model.categories[1].tasks[0].completionCount, 3)
        XCTAssertEqual(model.categories[1].tasks[0].ratingText, "最近自评：5/5")
        XCTAssertEqual(model.categories[1].tasks[1].completionText, "已完成 0 次")
        XCTAssertEqual(model.categories[1].tasks[1].ratingText, "尚未自评")
        XCTAssertEqual(model.history.map(\.id), ["302", "304", "303", "301", "300"])
        XCTAssertEqual(model.history.first?.title, "完成时的标题", "历史标题不能被当前模板标题替换")
        XCTAssertEqual(model.history.filter { $0.taskId == "removed-task" }.count, 1)
    }

    func testHistoryFailureDoesNotPretendZeroAndRefreshRecovers() async throws {
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([speakingTaskJSON()]), MockHTTPResponse(statusCode: 503),
            try speakingTasksJSON([speakingCompletionJSON(rating: 2)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        await model.refresh()
        XCTAssertTrue(model.hasLoadedTasks)
        XCTAssertFalse(model.hasLoadedHistory)
        XCTAssertNil(model.tasksError)
        XCTAssertNotNil(model.historyError)
        XCTAssertEqual(model.categories.first?.tasks.first?.completionText, "完成次数待加载")
        XCTAssertEqual(model.categories.first?.tasks.first?.ratingText, "最近自评待加载")
        await model.refreshHistory()
        XCTAssertTrue(model.hasLoadedHistory)
        XCTAssertNil(model.historyError)
        XCTAssertEqual(model.categories.first?.tasks.first?.completionText, "已完成 1 次")
        XCTAssertEqual(model.categories.first?.tasks.first?.ratingText, "最近自评：2/5")
    }

    func testFailedRefreshRetainsRowsAndHistoryAndSuccessfulEmptyClearsThem() async throws {
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([speakingTaskJSON()]), try speakingTasksJSON([speakingCompletionJSON()]),
            MockHTTPResponse(statusCode: 500), MockHTTPResponse(statusCode: 503),
            try speakingTasksJSON([] as [[String: Any]]), try speakingTasksJSON([] as [[String: Any]])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        await model.refresh()
        await model.refresh()
        XCTAssertEqual(model.tasks.count, 1)
        XCTAssertEqual(model.history.count, 1)
        XCTAssertNotNil(model.tasksError)
        XCTAssertNotNil(model.historyError)
        await model.refresh()
        XCTAssertTrue(model.hasLoadedTasks)
        XCTAssertTrue(model.hasLoadedHistory)
        XCTAssertTrue(model.tasks.isEmpty)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertTrue(model.categories.isEmpty)
        XCTAssertNil(model.tasksError)
        XCTAssertNil(model.historyError)
    }

    func testListFailureStillLoadsHistoryAndCanRecoverDirectory() async throws {
        let script = SpeakingTasksResponseScript([
            MockHTTPResponse(statusCode: 503), try speakingTasksJSON([speakingCompletionJSON()]),
            try speakingTasksJSON([speakingTaskJSON()]), try speakingTasksJSON([speakingCompletionJSON()])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        await model.refresh()
        XCTAssertFalse(model.hasLoadedTasks)
        XCTAssertTrue(model.hasLoadedHistory)
        XCTAssertEqual(model.history.count, 1)
        XCTAssertNotNil(model.tasksError)
        await model.refresh()
        XCTAssertTrue(model.hasLoadedTasks)
        XCTAssertNil(model.tasksError)
        XCTAssertEqual(model.categories.first?.tasks.first?.completionCount, 1)
    }

    func testHistorySortsActualTimeAndNumericLargeIDsWithoutDroppingRecords() async throws {
        // 接口最多返回 100 条；全部保留，不能套用语法模块每题最近 20 条的规则。
        var records = (1...96).map { speakingCompletionJSON(String($0), createdAt: "2026-12-01T00:00:00Z") }
        records += [
            speakingCompletionJSON("9223372036854775806", createdAt: "2026-12-06T10:00:00Z"),
            speakingCompletionJSON("9223372036854775807", createdAt: "2026-12-06T11:00:00+01:00"),
            speakingCompletionJSON("99", createdAt: "2026-12-06T10:00:00.25Z"),
            speakingCompletionJSON("100", createdAt: "bad-time")
        ]
        let response = try speakingTasksJSON(records)
        let harness = try NetworkTestHarness { _ in response }
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        await model.refreshHistory()
        XCTAssertEqual(model.history.count, 100)
        XCTAssertEqual(Array(model.history.prefix(4)).map(\.id), ["99", "9223372036854775807", "9223372036854775806", "96"])
        XCTAssertEqual(model.history.last?.id, "100")
    }

    func testPostReceiptSurvivesOlderGetArrivingLaterAndReplayDoesNotDoubleCount() async throws {
        let started = expectation(description: "旧历史请求已到达")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let old = try speakingTasksJSON([speakingCompletionJSON("300", rating: 1)])
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([speakingTaskJSON()]), old,
            try speakingTasksJSON([speakingCompletionJSON("301", rating: 5), speakingCompletionJSON("300", rating: 1)])
        ])
        // 只暂停 URLProtocol 后台回调，不能在 MainActor 上等信号，否则提交无法开始。
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.chunks == old.chunks {
                started.fulfill()
                guard release.wait(timeout: .now() + 5) == .success else {
                    XCTFail("旧响应未按时释放")
                    return MockHTTPResponse(statusCode: 500)
                }
            }
            return response
        }
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        // 先准备真实服务解析的 POST 回执，再暂停 GET 并交付它。
        // URLProtocol 可能使用串行回调队列，不能在暂停一个回调时等待另一个网络请求。
        let postHarness = try NetworkTestHarness { _ in
            try speakingTasksJSON(speakingCompletionJSON("301", rating: 5))
        }
        let receipt = try await speakingTasksTestService(postHarness).complete(taskId: "daily-cafe", body: SpeakingTaskCompletionRequest(
            templateVersion: 1, selfRating: 5, reflection: ""
        ), key: UUID())
        let loading = Task { await model.refresh() }
        defer { loading.cancel() }
        await fulfillment(of: [started], timeout: 2)
        model.accept(receipt)
        model.accept(receipt)
        XCTAssertEqual(model.history.map(\.id), ["301"])
        release.signal()
        await loading.value
        XCTAssertEqual(model.history.map(\.id), ["301", "300"])
        XCTAssertEqual(model.categories.first?.tasks.first?.completionCount, 2)
        XCTAssertEqual(model.categories.first?.tasks.first?.latestCompletion?.selfRating, 5)
        await model.refreshHistory()
        XCTAssertEqual(model.history.map(\.id), ["301", "300"], "后续 GET 确认同一回执时不重复计数")
    }

    func testHistoryPageWaitsForSharedRequestWhenListPageTaskIsCancelled() async throws {
        let started = expectation(description: "列表发起的历史请求已暂停")
        let joined = expectation(description: "历史页已开始等待同一请求")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([speakingTaskJSON()]), try speakingTasksJSON([speakingCompletionJSON()])
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if request.url?.path == "/api/v1/me/speaking-task-completions" {
                started.fulfill()
                guard release.wait(timeout: .now() + 5) == .success else {
                    XCTFail("历史请求未按时释放")
                    return MockHTTPResponse(statusCode: 500)
                }
            }
            return response
        }
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        let listPage = Task { await model.refresh() }
        defer { listPage.cancel() }
        await fulfillment(of: [started], timeout: 2)
        let historyPage = Task {
            joined.fulfill()
            await model.refreshHistory()
        }
        defer { historyPage.cancel() }
        await fulfillment(of: [joined], timeout: 2)
        listPage.cancel()
        XCTAssertTrue(model.isLoadingHistory)
        XCTAssertFalse(model.hasLoadedHistory)
        release.signal()
        await historyPage.value
        await listPage.value
        XCTAssertTrue(model.hasLoadedHistory)
        XCTAssertFalse(model.isLoadingHistory)
        XCTAssertEqual(model.history.map(\.id), ["301"])
        XCTAssertNil(model.historyError)
        XCTAssertEqual(harness.requests.count, 2, "两个页面共用一次历史 GET，页面取消不应导致漏载或重复请求")
    }

    func testDetailCacheRetainsPendingRequestAcrossNavigationAndSuccessUpdatesSharedHistory() async throws {
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([speakingTaskJSON()]), try speakingTasksJSON([] as [[String: Any]]),
            MockHTTPResponse(error: URLError(.networkConnectionLost)), try speakingTasksJSON(speakingCompletionJSON(rating: 4)),
            try speakingTasksJSON([speakingCompletionJSON(rating: 4)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTasksModel(service: speakingTasksTestService(harness))
        await model.refresh()
        let task = try XCTUnwrap(model.tasks.first)
        let detail = model.detail(for: task)
        detail.updateRating(4)
        let saved = await detail.submit()
        XCTAssertFalse(saved)
        XCTAssertTrue(model.detail(for: task) === detail)
        XCTAssertTrue(model.detail(for: task).hasPendingCompletion)
        let confirmed = await model.detail(for: task).retryPending()
        XCTAssertTrue(confirmed)
        XCTAssertEqual(model.history.count, 1)
        XCTAssertEqual(model.categories.first?.tasks.first?.ratingText, "最近自评：4/5")
        await model.refreshHistory()
        XCTAssertEqual(model.history.count, 1, "GET 与 POST 中同一个记录只能算一次")
        XCTAssertEqual(model.categories.first?.tasks.first?.completionCount, 1)
    }
}

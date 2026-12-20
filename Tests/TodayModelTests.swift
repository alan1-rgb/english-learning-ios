import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class TodayModelTests: XCTestCase {
    func testSummaryUsesQueueQuotaAndSeparateDueEndpoint() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = TodayModel(service: studyTestService(harness))
        await model.refresh()
        XCTAssertEqual(model.queue?.newWordsUsed, 2)
        XCTAssertEqual(model.queue?.dailyNewLimit, 20)
        XCTAssertEqual(model.queue?.localDate, "2026-12-06")
        XCTAssertEqual(model.queue?.timezone, "Asia/Shanghai")
        XCTAssertEqual(model.dueCount, 1, "到期数量不能用混合新词的 queue.items.count 代替")
        XCTAssertEqual(model.dueCountText, "1")
        XCTAssertEqual(Set(harness.requests.compactMap { $0.url?.path }),
                       ["/api/v1/study/queue", "/api/v1/study/due"])
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
    }

    /// 连续天数只取统计概览；今日队列仍保留原来的两个接口和独立状态。
    func testStreakUsesOverviewAndDoesNotChangeExistingSummary() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/statistics/overview" {
                XCTAssertEqual(request.httpMethod, "GET")
                return try statisticsJSON(statisticsOverviewJSON())
            }
            return try server.handle(request)
        }
        let model = TodayModel(service: studyTestService(harness))
        XCTAssertNil(model.streakDays)
        await model.refresh()
        XCTAssertNil(model.streakDays, "原有 refresh 不应隐式发起统计请求")
        let previousWord = model.queue?.items.first?.wordId
        let previousDue = model.dueCount
        let previousCount = harness.requests.count

        await model.refreshStreak()

        XCTAssertEqual(model.streakDays, 9)
        XCTAssertEqual(model.queue?.items.first?.wordId, previousWord)
        XCTAssertEqual(model.dueCount, previousDue)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, previousCount + 1)
        XCTAssertEqual(harness.requests.last?.url?.path, "/api/v1/statistics/overview")
    }

    func testStreakFailurePreservesExistingSummaryErrorAndCanRetryWithZeroDays() async throws {
        // 先制造今日队列错误，证明统计刷新不会清掉属于另一个模块的错误提示。
        let stub = StatisticsResponseStub(overview: MockHTTPResponse(statusCode: 503),
                                          forecast: MockHTTPResponse(statusCode: 500))
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/statistics/overview" { return try stub.handle(request) }
            return MockHTTPResponse(statusCode: 500)
        }
        let model = TodayModel(service: studyTestService(harness))
        await model.refresh()
        let previousError = try XCTUnwrap(model.errorMessage)
        await model.refreshStreak()
        XCTAssertNil(model.streakDays, "首次失败应保持未知，不能伪造 0 天")
        XCTAssertEqual(model.errorMessage, previousError)

        var json = statisticsOverviewJSON()
        json["streakDays"] = 0
        stub.replace(overview: try statisticsJSON(json), forecast: MockHTTPResponse(statusCode: 500))
        await model.refreshStreak()
        XCTAssertEqual(model.streakDays, 0, "服务端返回的 0 天是有效结果")
        XCTAssertEqual(model.errorMessage, previousError)

        stub.replace(overview: MockHTTPResponse(chunks: [Data("bad-json".utf8)]),
                     forecast: MockHTTPResponse(statusCode: 500))
        await model.refreshStreak()
        XCTAssertEqual(model.streakDays, 0, "后续解码失败保留上次成功值")
        XCTAssertEqual(model.errorMessage, previousError)
        XCTAssertNil(model.queue)
        XCTAssertFalse(model.isLoading)
    }

    func testStreakCancellationAndRapidReentryDoNotBlockNewRefresh() async throws {
        // 用保持连接的响应验证真实 URLSession 取消，不用 sleep 猜测网络时序。
        for cancelParent in [true, false] {
            let started = expectation(description: "连续天数旧请求已挂起")
            let stopped = expectation(description: "连续天数旧请求已取消")
            let hanging = MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            let stub = StatisticsResponseStub(overview: hanging, forecast: MockHTTPResponse(statusCode: 500))
            let harness = try NetworkTestHarness { request in
                let response = try stub.handle(request)
                if response.keepsConnectionOpen { started.fulfill() }
                return response
            }
            let model = TodayModel(service: studyTestService(harness))
            let first = Task { await model.refreshStreak() }
            defer { first.cancel() }
            await fulfillment(of: [started], timeout: 3)
            XCTAssertFalse(model.isLoading, "统计刷新不应开启今日队列的加载状态")
            stub.replace(overview: try statisticsJSON(statisticsOverviewJSON()),
                         forecast: MockHTTPResponse(statusCode: 500))
            if cancelParent { first.cancel() }
            await model.refreshStreak()
            await first.value
            await fulfillment(of: [stopped], timeout: 3)
            XCTAssertEqual(model.streakDays, 9)
            XCTAssertNil(model.queue)
            XCTAssertNil(model.errorMessage)
            XCTAssertEqual(harness.requests.count, 2)
        }
    }

    func testCancelledStreakTaskAndExpiredSessionDoNotStartRequests() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("已取消任务或过期会话不能请求统计")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = TodayModel(service: studyTestService(harness, context: context))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await model.refreshStreak()
        }
        await cancelled.value
        // 模型创建时已绑定会话；换账号后即使首次调用，也不能读取新账号的统计。
        context.advance()
        await model.refreshStreak()
        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertNil(model.streakDays)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testFullDuePageShowsLowerBoundAndDisabledFlagIsPreserved() async throws {
        let server = try StudyMockServer(schedulingEnabled: false)
        server.duePage = try StudyMockServer.queue((1...100).map { String($0) }, schedulingEnabled: false)
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = TodayModel(service: studyTestService(harness))
        await model.refresh()
        XCTAssertEqual(model.dueCountText, "100+")
        XCTAssertEqual(model.queue?.schedulingEnabled, false)
        XCTAssertFalse(model.queue?.items.isEmpty ?? true, "调度关闭不代表没有可浏览的词条")
    }

    func testRefreshFailureRetainsLastCompleteSummary() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101"]), Data("bad-json".utf8)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = TodayModel(service: studyTestService(harness))
        await model.refresh()
        await model.refresh()
        XCTAssertEqual(model.queue?.items.first?.wordId, "101")
        XCTAssertEqual(model.dueCount, 1)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }
}

/// 验证 Web 的秒数舍入和单位边界；特别保留“60 分钟后 / 24 小时后”，不擅自改变产品口径。
final class StudyIntervalTests: XCTestCase {
    func testWebIntervalBoundariesAndClockIndependence() {
        let cases: [(Double, String)] = [
            (-10, "0 秒后"), (0, "0 秒后"), (59, "59 秒后"), (59.6, "1 分钟后"),
            (60, "1 分钟后"), (90, "2 分钟后"), (3_599, "60 分钟后"),
            (3_600, "1 小时后"), (86_399, "24 小时后"), (86_400, "1 天后"),
            (129_600, "2 天后")
        ]
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let review = Date(timeIntervalSince1970: 1_000_000)
        for (seconds, expected) in cases {
            let schedule = StudyPreview.Schedule(
                due: formatter.string(from: review.addingTimeInterval(seconds)),
                lastReview: formatter.string(from: review)
            )
            XCTAssertEqual(schedule.intervalText, expected, "间隔：\(seconds)")
        }
    }

    func testMissingRatingInvalidDateAndWholeSecondISOTime() {
        let preview = StudyPreview(wordId: "1", version: 0, ratings: [:])
        XCTAssertEqual(preview.intervalText(for: .again), "正在读取…")
        XCTAssertEqual(StudyPreview.Schedule(due: "invalid", lastReview: "invalid").intervalText, "正在读取…")
        XCTAssertEqual(StudyPreview.Schedule(
            due: "2026-12-06T00:01:00Z", lastReview: "2026-12-06T00:00:00Z"
        ).intervalText, "1 分钟后")
    }
}

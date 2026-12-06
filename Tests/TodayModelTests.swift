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

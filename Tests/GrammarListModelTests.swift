import Foundation
import Combine
import XCTest
@testable import EnglishLearning

/// 页面状态由 MainActor 串行访问；响应脚本只控制服务器返回什么，不替代列表模型。
@MainActor
final class GrammarListModelTests: XCTestCase {
    func testRefreshGroupsServerOrderAndJoinsSummaryByPointID() async throws {
        // 先分别构造目录和汇总的 JSON 数组，再组装响应，保留服务器原有的返回顺序。
        let points: [[String: Any]] = [
            grammarPointSummary("3", category: "时态"),
            grammarPointSummary("1", category: "从句"),
            grammarPointSummary("2", category: "时态")
        ]
        let summaries: [[String: Any]] = [grammarSummary("2", first: 3, correct: 2), grammarSummary("1")]
        let responses: [MockHTTPResponse] = [try grammarJSON(points), try grammarJSON(summaries)]
        let script = GrammarResponseScript(responses)
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarListModel(service: grammarTestService(harness))
        XCTAssertFalse(model.hasLoaded)
        await model.refresh()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.summaryError)
        XCTAssertEqual(model.points.map(\.id), ["3", "1", "2"])
        XCTAssertEqual(model.categories.map(\.name), ["时态", "从句"])
        // 给嵌套 map 明确的输入和输出类型，XCTest 只需比较两个二维字符串数组。
        let groupedPointIDs: [[String]] = model.categories.map { (category: GrammarCategory) -> [String] in
            category.points.map(\GrammarPointRow.id)
        }
        XCTAssertEqual(groupedPointIDs, [["3", "2"], ["1"]])
        XCTAssertEqual(model.categories[0].points[0].firstRateText, "暂无统计")
        XCTAssertEqual(model.categories[0].points[1].firstRateText, "2/3（67%）")
        XCTAssertEqual(model.categories[1].points[0].firstRateText, "未作答")
        XCTAssertEqual(harness.requests.map { $0.url?.path }, ["/api/v1/grammar-points", "/api/v1/me/grammar/summary"])
    }

    func testSummaryFailureKeepsListUsableAndNextRefreshRecoversStatistics() async throws {
        let script = GrammarResponseScript([
            try grammarJSON([grammarPointSummary()]), MockHTTPResponse(statusCode: 503),
            try grammarJSON([grammarPointSummary()]), try grammarJSON([grammarSummary(first: 2, correct: 1)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarListModel(service: grammarTestService(harness))
        await model.refresh()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.points.map(\.id), ["42"])
        XCTAssertNil(model.errorMessage, "汇总失败不能伪装成目录失败而隐藏列表")
        XCTAssertNotNil(model.summaryError)
        XCTAssertEqual(model.categories.first?.points.first?.firstRateText, "暂无统计")
        XCTAssertFalse(model.isLoading)
        await model.refresh()
        XCTAssertNil(model.summaryError)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.categories.first?.points.first?.firstRateText, "1/2（50%）")
        XCTAssertEqual(harness.requests.count, 4)
    }

    func testFailedSummaryRefreshRetainsOldStatisticsWithWarning() async throws {
        let script = GrammarResponseScript([
            try grammarJSON([grammarPointSummary()]), try grammarJSON([grammarSummary(first: 4, correct: 3)]),
            try grammarJSON([grammarPointSummary(), grammarPointSummary("43")]), MockHTTPResponse(statusCode: 500)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarListModel(service: grammarTestService(harness))
        await model.refresh()
        await model.refresh()
        XCTAssertEqual(model.points.map(\.id), ["42", "43"])
        XCTAssertEqual(model.categories[0].points[0].firstRateText, "3/4（75%）")
        XCTAssertEqual(model.categories[0].points[1].firstRateText, "暂无统计")
        XCTAssertNotNil(model.summaryError, "保留旧成绩时必须明确提醒用户统计可能未更新")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.count, 4)
    }

    func testListFailureCanRecoverAndFailedRefreshKeepsRowsUntilSuccessfulEmptyResponse() async throws {
        let script = GrammarResponseScript([
            MockHTTPResponse(statusCode: 500), try grammarJSON([] as [[String: Any]]),
            try grammarJSON([grammarPointSummary()]), try grammarJSON([grammarSummary()]),
            MockHTTPResponse(statusCode: 503), try grammarJSON([grammarSummary(first: 1, correct: 1)]),
            try grammarJSON([] as [[String: Any]]), try grammarJSON([] as [[String: Any]])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarListModel(service: grammarTestService(harness))
        await model.refresh()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.summaryError)
        await model.refresh()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.points.map(\.id), ["42"])
        await model.refresh()
        XCTAssertEqual(model.points.map(\.id), ["42"])
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.categories.first?.points.first?.firstRateText, "1/1（100%）")
        await model.refresh()
        XCTAssertTrue(model.hasLoaded, "成功的空目录也属于已加载状态")
        XCTAssertTrue(model.points.isEmpty)
        XCTAssertTrue(model.categories.isEmpty)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.summaryError)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.count, 8)
    }

    func testAlreadyStartedQueuedRefreshRetriesOnFreshTaskWhenEitherGetIsCancelled() async throws {
        // 一轮刷新有目录 GET 和汇总 GET，分别取消这两个阶段，覆盖两个取消出口。
        // 必须等排队请求真正开始后才取消，否则只能测到尚未消费的刷新标记。
        for cancelSummary in [false, true] {
            let oldStarted = expectation(description: "原目录响应暂停，允许排入刷新需求")
            let queuedStarted = expectation(description: cancelSummary ? "排队汇总 GET 已开始" : "排队目录 GET 已开始")
            let recovered = expectation(description: "独立任务已应用最新成绩并完成刷新")
            let release = DispatchSemaphore(value: 0)
            defer { release.signal() }
            let oldPoints = try grammarJSON([grammarPointSummary("42")])
            var responses = [oldPoints, try grammarJSON([grammarSummary("42", first: 3, correct: 2)])]
            if cancelSummary { responses.append(try grammarJSON([grammarPointSummary("43")])) }
            responses.append(MockHTTPResponse(keepsConnectionOpen: true))
            responses.append(try grammarJSON([grammarPointSummary("44")]))
            responses.append(try grammarJSON([grammarSummary("44", first: 7, correct: 6)]))
            let script = GrammarResponseScript(responses)
            let harness = try NetworkTestHarness { request in
                let response = try script.handle(request)
                if response.chunks == oldPoints.chunks {
                    oldStarted.fulfill()
                    // 只暂停 URLProtocol 的后台回调，不阻塞 MainActor；超时与 defer 防止死等。
                    guard release.wait(timeout: .now() + 5) == .success else {
                        XCTFail("测试未释放原目录响应")
                        return MockHTTPResponse(statusCode: 500)
                    }
                }
                if response.keepsConnectionOpen { queuedStarted.fulfill() }
                return response
            }
            let model = GrammarListModel(service: grammarTestService(harness))
            let subscription = model.$isLoading.sink { loading in
                if !loading && model.summaries.first?.firstAttempts == 7 { recovered.fulfill() }
            }
            defer { subscription.cancel() }
            let refresh = Task { await model.refresh() }
            defer { refresh.cancel() }
            await fulfillment(of: [oldStarted], timeout: 2)
            await model.refresh()
            XCTAssertEqual(harness.requests.count, 1)
            release.signal()
            await fulfillment(of: [queuedStarted], timeout: 2)
            XCTAssertTrue(model.isLoading)
            XCTAssertEqual(model.summaries.first?.firstAttempts, 3)
            XCTAssertEqual(model.points.first?.id, cancelSummary ? "43" : "42")
            XCTAssertEqual(harness.requests.last?.url?.path,
                           cancelSummary ? "/api/v1/me/grammar/summary" : "/api/v1/grammar-points")
            refresh.cancel()
            await refresh.value
            await fulfillment(of: [recovered], timeout: 2)
            XCTAssertEqual(model.points.map(\.id), ["44"])
            XCTAssertEqual(model.summaries.first?.pointId, "44")
            XCTAssertEqual(model.summaries.first?.firstAttempts, 7)
            XCTAssertEqual(model.summaries.first?.firstCorrect, 6)
            XCTAssertTrue(model.hasLoaded)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.errorMessage)
            XCTAssertNil(model.summaryError)
            XCTAssertEqual(harness.requests.count, cancelSummary ? 6 : 5,
                           "已消费的排队需求被取消后，应由新任务完整补读目录和汇总")
        }
    }

    func testQueuedRefreshSurvivesCancellationOfOlderSummaryRequest() async throws {
        let started = expectation(description: "旧汇总请求已经挂起")
        let refreshed = expectation(description: "排队刷新已收到新成绩且结束加载")
        let script = GrammarResponseScript([
            try grammarJSON([grammarPointSummary()]), MockHTTPResponse(keepsConnectionOpen: true),
            try grammarJSON([grammarPointSummary()]), try grammarJSON([grammarSummary(first: 7, correct: 6)])
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = GrammarListModel(service: grammarTestService(harness))
        // 订阅加载结束而非睡眠等待：独立恢复任务可能在旧任务返回之后才完成。
        let subscription = model.$isLoading.sink { loading in
            if !loading && model.summaries.first?.firstAttempts == 7 { refreshed.fulfill() }
        }
        defer { subscription.cancel() }
        let oldRefresh = Task { await model.refresh() }
        defer { oldRefresh.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoading)
        await model.refresh()
        await model.refresh()
        XCTAssertEqual(harness.requests.count, 2, "忙碌期间多次刷新应合并，而不是并发发出 GET")
        oldRefresh.cancel()
        await oldRefresh.value
        await fulfillment(of: [refreshed], timeout: 2)
        XCTAssertEqual(model.summaries.first?.firstAttempts, 7)
        XCTAssertEqual(model.summaries.first?.firstCorrect, 6)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.summaryError)
        XCTAssertEqual(harness.requests.count, 4)
    }
}

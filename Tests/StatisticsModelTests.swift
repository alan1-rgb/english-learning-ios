import Foundation
import XCTest
@testable import EnglishLearning

/// 不替换业务模型或服务，只拦截 URLSession 请求；由生产代码执行并发读取、解码和状态更新。
@MainActor
final class StatisticsModelTests: XCTestCase {
    func testRefreshPublishesCompleteSnapshotAndForecastRows() async throws {
        let stub = StatisticsResponseStub(
            overview: try statisticsJSON(statisticsOverviewJSON()),
            forecast: try statisticsJSON(statisticsForecastJSON())
        )
        let harness = try NetworkTestHarness(handler: stub.handle)
        let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))
        XCTAssertNil(model.snapshot)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)

        await model.refresh()

        let snapshot = try XCTUnwrap(model.snapshot)
        XCTAssertEqual(snapshot.overview.learnedWords, 120)
        XCTAssertEqual(snapshot.overview.spelling.accuracyText, "75.0%")
        XCTAssertEqual(snapshot.forecast.overdueWords, 5)
        XCTAssertEqual(snapshot.forecast.rows.map(\.dueWords), [3, 0, 12])
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        // 并发任务不承诺发出请求的先后次序，所以比较集合而不是依赖网络调度顺序。
        let paths = Set(harness.requests.compactMap { $0.url?.path })
        XCTAssertEqual(paths, Set(["/api/v1/statistics/overview", "/api/v1/statistics/review-forecast"]))
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testEitherInitialEndpointFailureShowsErrorWithoutPartialSnapshotAndRetryRecovers() async throws {
        for overviewFails in [true, false] {
            let overview = try statisticsJSON(statisticsOverviewJSON())
            let forecast = try statisticsJSON(statisticsForecastJSON())
            let failure = MockHTTPResponse(statusCode: 503)
            let stub = StatisticsResponseStub(overview: overviewFails ? failure : overview,
                                              forecast: overviewFails ? forecast : failure)
            let harness = try NetworkTestHarness(handler: stub.handle)
            let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))

            await model.refresh()

            XCTAssertNil(model.snapshot, "任一接口失败，都不能用半份数据拼成统计页面")
            XCTAssertTrue(model.errorMessage?.contains("统计加载失败") == true)
            XCTAssertTrue(model.errorMessage?.contains("503") == true)
            XCTAssertFalse(model.isLoading)
            stub.replace(overview: overview, forecast: forecast)

            await model.refresh()

            XCTAssertNotNil(model.snapshot)
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
        }
    }

    func testFailedRefreshKeepsWholePreviousSnapshotWithWarningThenReplacesBothOnRetry() async throws {
        for overviewFails in [true, false] {
            let stub = StatisticsResponseStub(
                overview: try statisticsJSON(statisticsOverviewJSON()),
                forecast: try statisticsJSON(statisticsForecastJSON())
            )
            let harness = try NetworkTestHarness(handler: stub.handle)
            let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))
            await model.refresh()
            let previous = try XCTUnwrap(model.snapshot)

            // 新数据故意变更日期、时区、计数；任一请求失败时，不能混入任何一个新字段。
            let overviewJSON = statisticsOverviewJSON(localDate: "2026-12-08", timezone: "Pacific/Kiritimati",
                                                       learnedWords: 200, accuracy: NSNull())
            let forecastJSON = statisticsForecastJSON(localDate: "2026-12-08", timezone: "Pacific/Kiritimati",
                                                       overdueWords: 17, days: [])
            let overview = try statisticsJSON(overviewJSON)
            let forecast = try statisticsJSON(forecastJSON)
            let failure = MockHTTPResponse(statusCode: 500)
            stub.replace(overview: overviewFails ? failure : overview, forecast: overviewFails ? forecast : failure)

            await model.refresh()

            XCTAssertEqual(model.snapshot, previous)
            XCTAssertTrue(model.errorMessage?.contains("上次成功加载的数据") == true)
            XCTAssertFalse(model.isLoading)
            stub.replace(overview: overview, forecast: forecast)

            await model.refresh()

            let updated = try XCTUnwrap(model.snapshot)
            XCTAssertNotEqual(updated, previous)
            XCTAssertEqual(updated.overview.localDate, "2026-12-08")
            XCTAssertEqual(updated.overview.timezone, "Pacific/Kiritimati")
            XCTAssertEqual(updated.overview.learnedWords, 200)
            XCTAssertEqual(updated.overview.spelling.accuracyText, "暂无数据")
            XCTAssertEqual(updated.forecast.localDate, "2026-12-08")
            XCTAssertEqual(updated.forecast.timezone, "Pacific/Kiritimati")
            XCTAssertEqual(updated.forecast.overdueWords, 17)
            XCTAssertTrue(updated.forecast.rows.isEmpty)
            XCTAssertNil(model.errorMessage)
        }
    }

    func testDecodingFailureDoesNotPublishPartialData() async throws {
        // HTTP 200 并不保证响应符合契约；解码失败必须走错误状态，不能用全零冒充成功。
        let malformed = MockHTTPResponse(chunks: [Data("{\"learnedWords\":120}".utf8)])
        let stub = StatisticsResponseStub(overview: malformed,
                                          forecast: try statisticsJSON(statisticsForecastJSON()))
        let harness = try NetworkTestHarness(handler: stub.handle)
        let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))

        await model.refresh()

        XCTAssertNil(model.snapshot)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testInFlightRefreshIsDeduplicatedAndCancellationRetainsPreviousSnapshotWithoutError() async throws {
        // 分别覆盖首次进入就返回，以及已经有旧统计时取消刷新；两种情况都必须能再次加载。
        for hasPreviousSnapshot in [false, true] {
            let started = expectation(description: "两个统计请求均已挂起")
            started.expectedFulfillmentCount = 2
            let stopped = expectation(description: "两个统计请求均已取消")
            stopped.expectedFulfillmentCount = 2
            let overview = try statisticsJSON(statisticsOverviewJSON())
            let forecast = try statisticsJSON(statisticsForecastJSON())
            let stub = StatisticsResponseStub(overview: overview, forecast: forecast)
            let harness = try NetworkTestHarness { request in
                let response = try stub.handle(request)
                if response.keepsConnectionOpen { started.fulfill() }
                return response
            }
            let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))
            if hasPreviousSnapshot { await model.refresh() }
            let previous = model.snapshot
            let previousRequestCount = harness.requests.count
            let hanging = MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            stub.replace(overview: hanging, forecast: hanging)

            let refresh = Task { await model.refresh() }
            defer { refresh.cancel() }
            await fulfillment(of: [started], timeout: 3)
            XCTAssertTrue(model.isLoading)
            XCTAssertEqual(model.snapshot, previous)

            await model.refresh()
            XCTAssertEqual(harness.requests.count, previousRequestCount + 2, "忙碌时不能重复发出另一组请求")
            refresh.cancel()
            await refresh.value
            await fulfillment(of: [stopped], timeout: 3)

            XCTAssertEqual(model.snapshot, previous)
            XCTAssertNil(model.errorMessage, "离页取消不应显示网络错误")
            XCTAssertFalse(model.isLoading)
            stub.replace(overview: overview, forecast: forecast)
            await model.refresh()
            XCTAssertNotNil(model.snapshot)
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
        }
    }

    func testEitherEndpointFailureFinishesWithoutWaitingForOtherHangingEndpoint() async throws {
        for overviewFails in [true, false] {
            let finished = expectation(description: "任一接口失败后应取消另一接口，不等网络超时")
            let failure = MockHTTPResponse(statusCode: 503)
            let hanging = MockHTTPResponse(keepsConnectionOpen: true)
            let stub = StatisticsResponseStub(overview: overviewFails ? failure : hanging,
                                              forecast: overviewFails ? hanging : failure)
            let harness = try NetworkTestHarness(handler: stub.handle)
            let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))
            let refresh = Task {
                await model.refresh()
                finished.fulfill()
            }
            defer { refresh.cancel() }

            // 使用完成事件而非 sleep。若实现按固定顺序 await，预报失败而概览挂起时会超时失败。
            await fulfillment(of: [finished], timeout: 3)
            // 即使断言超时也清理测试任务，防止一次回归把未结束的请求遗留给后续测试。
            refresh.cancel()
            await refresh.value
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.snapshot)
            XCTAssertTrue(model.errorMessage?.contains("503") == true)
        }
    }

    func testAlreadyCancelledTaskDoesNotStartNetworkRequests() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("已取消的页面任务不应访问网络")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))
        let refresh = Task {
            // 在任务自身内部取消，避免“创建后才取消”与网络开始之间的不确定竞态。
            withUnsafeCurrentTask { $0?.cancel() }
            await model.refresh()
        }
        await refresh.value
        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testExpiredSessionCancelsRefreshWithoutBorrowingNewCredentials() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧统计页面不应读取新账号数据")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = StatisticsService(client: statisticsTestClient(harness, context: context, store: store))
        let model = StatisticsModel(service: service)
        await store.setToken("account-b")
        context.advance()

        await model.refresh()

        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertNil(model.snapshot)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testEachResponseKeepsItsOwnDateAndTimezoneAcrossMidnight() async throws {
        // 模拟两个并行响应跨过服务端午夜；页面保留各自的日期元数据，不能统一改成设备的“今天”。
        let overviewJSON = statisticsOverviewJSON(localDate: "2030-03-09", timezone: "America/New_York")
        let days: [[String: Any]] = [
            ["localDate": "2030-03-10", "dueWords": 0],
            ["localDate": "2030-03-11", "dueWords": 2]
        ]
        let forecastJSON = statisticsForecastJSON(localDate: "2030-03-10", timezone: "America/New_York",
                                                   days: days)
        let stub = StatisticsResponseStub(overview: try statisticsJSON(overviewJSON),
                                          forecast: try statisticsJSON(forecastJSON))
        let harness = try NetworkTestHarness(handler: stub.handle)
        let model = StatisticsModel(service: StatisticsService(client: statisticsTestClient(harness)))

        await model.refresh()

        let snapshot = try XCTUnwrap(model.snapshot)
        XCTAssertEqual(snapshot.overview.localDate, "2030-03-09")
        XCTAssertEqual(snapshot.forecast.localDate, "2030-03-10")
        XCTAssertEqual(snapshot.forecast.rows.map(\.isToday), [true, false])
        XCTAssertEqual(snapshot.forecast.rows.map(\.dateText), ["2030-03-10（今天）", "2030-03-11"])
        XCTAssertEqual(snapshot.overview.timezone, "America/New_York")
        XCTAssertEqual(snapshot.forecast.timezone, "America/New_York")
    }
}

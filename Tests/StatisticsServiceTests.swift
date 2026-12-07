import Foundation
import XCTest
@testable import EnglishLearning

/// 所有模型断言的数据均来自服务请求，不直接调用 JSONDecoder，也不替换 StatisticsService。
final class StatisticsServiceTests: XCTestCase {
    func testBothEndpointsUseExactGETPathsAndBearerWithoutQueryOrBody() async throws {
        let stub = StatisticsResponseStub(
            overview: try statisticsJSON(statisticsOverviewJSON()),
            forecast: try statisticsJSON(statisticsForecastJSON())
        )
        let harness = try NetworkTestHarness(handler: stub.handle)
        let service = StatisticsService(client: statisticsTestClient(harness))
        _ = try await service.overview()
        _ = try await service.reviewForecast()

        XCTAssertEqual(harness.requests.count, 2)
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/statistics/overview", "/api/v1/statistics/review-forecast"
        ])
        for request in harness.requests {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer statistics-test-token")
            XCTAssertEqual(request.url?.host, harness.baseURL.host)
            XCTAssertNil(request.url?.query, "日期、时区及 token 都不能擅自加入查询参数")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream, "URLSession 可能将正文转成流，两种形式都必须为空")
        }
    }

    func testOverviewDecodesEveryFieldAndCapitalizedRatingKeys() async throws {
        // 四个评分采用不同数字，既能检测大小写映射，也能检测属性之间是否误接了字段。
        let response = try statisticsJSON(statisticsOverviewJSON())
        let harness = try NetworkTestHarness { _ in response }
        let overview = try await StatisticsService(client: statisticsTestClient(harness)).overview()

        XCTAssertEqual(overview.localDate, "2026-12-07")
        XCTAssertEqual(overview.timezone, "Asia/Shanghai")
        XCTAssertEqual(overview.newWordsUsed, 7)
        XCTAssertEqual(overview.dailyNewLimit, 20)
        XCTAssertEqual(overview.learnedWords, 120)
        XCTAssertEqual(overview.dueWords, 15)
        XCTAssertEqual(overview.streakDays, 9)
        XCTAssertEqual(overview.flashcardRatings.again, 1)
        XCTAssertEqual(overview.flashcardRatings.hard, 2)
        XCTAssertEqual(overview.flashcardRatings.good, 3)
        XCTAssertEqual(overview.flashcardRatings.easy, 4)
        XCTAssertEqual(overview.spelling.total, 8)
        XCTAssertEqual(overview.spelling.correct, 6)
        XCTAssertEqual(overview.spelling.accuracy, 0.75)
        XCTAssertEqual(overview.spelling.accuracyText, "75.0%")
    }

    func testNullAccuracyDisplaysNoDataRatherThanZeroPercent() async throws {
        // NSNull 会被序列化为 JSON null，不是数字零，也不是字符串 "null"。
        let response = try statisticsJSON(statisticsOverviewJSON(accuracy: NSNull()))
        let harness = try NetworkTestHarness { _ in response }
        let overview = try await StatisticsService(client: statisticsTestClient(harness)).overview()
        XCTAssertNil(overview.spelling.accuracy)
        XCTAssertEqual(overview.spelling.accuracyText, "暂无数据")
    }

    func testMissingAccuracyDisplaysNoDataRatherThanDerivedPercent() async throws {
        var value = statisticsOverviewJSON()
        // 保留非零作答数量但完全省略 accuracy，确保客户端不会自行补算正确率。
        value["spelling"] = ["total": 8, "correct": 6]
        let response = try statisticsJSON(value)
        let harness = try NetworkTestHarness { _ in response }
        let overview = try await StatisticsService(client: statisticsTestClient(harness)).overview()
        XCTAssertNil(overview.spelling.accuracy)
        XCTAssertEqual(overview.spelling.accuracyText, "暂无数据")
    }

    func testAccuracyFormatsZeroOneAndFractionWithOneDecimalPlace() async throws {
        let cases: [(Double, String)] = [(0, "0.0%"), (1, "100.0%"), (0.125, "12.5%")]
        for (accuracy, expectedText) in cases {
            let response = try statisticsJSON(statisticsOverviewJSON(accuracy: accuracy))
            let harness = try NetworkTestHarness { _ in response }
            let overview = try await StatisticsService(client: statisticsTestClient(harness)).overview()
            XCTAssertEqual(overview.spelling.accuracy, accuracy)
            XCTAssertEqual(overview.spelling.accuracyText, expectedText)
        }
    }

    func testAccuracyUsesServerValueEvenWhenCountsDisagreeOrAreZero() async throws {
        // 第一组的 correct/total 为 75%，但服务端明确返回 12.5%；第二组不能进行除法。
        // 两组都必须展示服务端 accuracy，而不是客户端重算或把零次作答强制改成无数据。
        let counts: [(Int, Int)] = [(8, 6), (0, 0)]
        for (total, correct) in counts {
            var value = statisticsOverviewJSON()
            let spelling: [String: Any] = ["total": total, "correct": correct, "accuracy": 0.125]
            value["spelling"] = spelling
            let response = try statisticsJSON(value)
            let harness = try NetworkTestHarness { _ in response }
            let overview = try await StatisticsService(client: statisticsTestClient(harness)).overview()
            XCTAssertEqual(overview.spelling.total, total)
            XCTAssertEqual(overview.spelling.correct, correct)
            XCTAssertEqual(overview.spelling.accuracy, 0.125)
            XCTAssertEqual(overview.spelling.accuracyText, "12.5%")
        }
    }

    func testForecastDecodesEveryFieldAndRowsPreserveOrderDatesZeroAndExcludeOverdue() async throws {
        // 故意乱序并跳过一天：客户端不能排序、补齐日期、删除零值，或把积压加到今天。
        let days: [[String: Any]] = [
            ["localDate": "2026-12-10", "dueWords": 12],
            ["localDate": "2026-12-07", "dueWords": 3],
            ["localDate": "2026-12-08", "dueWords": 0]
        ]
        let response = try statisticsJSON(statisticsForecastJSON(overdueWords: 99, days: days))
        let harness = try NetworkTestHarness { _ in response }
        let forecast = try await StatisticsService(client: statisticsTestClient(harness)).reviewForecast()
        let expectedDates = ["2026-12-10", "2026-12-07", "2026-12-08"]
        let expectedCounts = [12, 3, 0]

        XCTAssertEqual(forecast.localDate, "2026-12-07")
        XCTAssertEqual(forecast.timezone, "Asia/Shanghai")
        XCTAssertEqual(forecast.overdueWords, 99)
        XCTAssertEqual(forecast.days.count, 3)
        XCTAssertEqual(forecast.days.map(\.localDate), expectedDates)
        XCTAssertEqual(forecast.days.map(\.dueWords), expectedCounts)
        let rows = forecast.rows
        XCTAssertEqual(rows.count, 3, "积压是独立统计，不应被插入预报列表")
        XCTAssertEqual(rows.map(\.localDate), expectedDates)
        XCTAssertEqual(rows.map(\.id), expectedDates)
        XCTAssertEqual(rows.map(\.dueWords), expectedCounts)
        XCTAssertEqual(rows.map(\.isToday), [false, true, false])
        XCTAssertEqual(rows.map(\.dateText), ["2026-12-10", "2026-12-07（今天）", "2026-12-08"])
    }

    func testEmptyForecastDaysRemainEmptyEvenWithOverdueWords() async throws {
        let response = try statisticsJSON(statisticsForecastJSON(overdueWords: 17, days: []))
        let harness = try NetworkTestHarness { _ in response }
        let forecast = try await StatisticsService(client: statisticsTestClient(harness)).reviewForecast()
        XCTAssertEqual(forecast.overdueWords, 17)
        XCTAssertTrue(forecast.days.isEmpty)
        XCTAssertTrue(forecast.rows.isEmpty, "没有每日预报时不能凭积压或本机日期生成假行")
    }

    func testServerDatesAndTimezonesArePreservedAndTodayUsesOnlyForecastLocalDate() async throws {
        // 使用远离当前日期的固定日历字符串，并覆盖国际日期变更线两侧的时区。
        // 不修改进程的全局时区，避免影响并行测试；两种时区都不能改变服务端日期字符串。
        let days: [[String: Any]] = [
            ["localDate": "2001-01-01", "dueWords": 2],
            ["localDate": "1999-12-31", "dueWords": 0]
        ]
        for timezone in ["Pacific/Kiritimati", "Pacific/Pago_Pago"] {
            let overviewJSON = statisticsOverviewJSON(localDate: "2001-01-01", timezone: timezone)
            let forecastJSON = statisticsForecastJSON(localDate: "1999-12-31", timezone: timezone, days: days)
            let stub = StatisticsResponseStub(
                overview: try statisticsJSON(overviewJSON), forecast: try statisticsJSON(forecastJSON)
            )
            let harness = try NetworkTestHarness(handler: stub.handle)
            let service = StatisticsService(client: statisticsTestClient(harness))
            let overview = try await service.overview()
            let forecast = try await service.reviewForecast()

            XCTAssertEqual(overview.localDate, "2001-01-01")
            XCTAssertEqual(overview.timezone, timezone)
            XCTAssertEqual(forecast.localDate, "1999-12-31")
            XCTAssertEqual(forecast.timezone, timezone)
            XCTAssertEqual(forecast.rows.map(\.localDate), ["2001-01-01", "1999-12-31"])
            XCTAssertEqual(forecast.rows.map(\.isToday), [false, true],
                           "今天只取预报自己的 localDate，不能取概览日期、设备日期或首行")
            XCTAssertEqual(forecast.rows.map(\.dateText), ["2001-01-01", "1999-12-31（今天）"])
        }
    }

    func testAllCountsLargerThanUInt32SurviveDecodingAndRowMapping() async throws {
        // iOS 的 Int 是 64 位；不同字段使用不同的大数，可以发现截断及字段错接问题。
        let large: Int = 4_294_967_296
        var overviewJSON = statisticsOverviewJSON(learnedWords: large + 2)
        overviewJSON["newWordsUsed"] = large
        overviewJSON["dailyNewLimit"] = large + 1
        overviewJSON["dueWords"] = large + 3
        overviewJSON["streakDays"] = large + 4
        let ratings: [String: Any] = [
            "Again": large + 5, "Hard": large + 6, "Good": large + 7, "Easy": large + 8
        ]
        let spelling: [String: Any] = ["total": large + 10, "correct": large + 9, "accuracy": 0.5]
        overviewJSON["flashcardRatings"] = ratings
        overviewJSON["spelling"] = spelling
        let days: [[String: Any]] = [["localDate": "2026-12-07", "dueWords": large + 12]]
        let forecastJSON = statisticsForecastJSON(overdueWords: large + 11, days: days)
        let stub = StatisticsResponseStub(
            overview: try statisticsJSON(overviewJSON), forecast: try statisticsJSON(forecastJSON)
        )
        let harness = try NetworkTestHarness(handler: stub.handle)
        let service = StatisticsService(client: statisticsTestClient(harness))
        let overview = try await service.overview()
        let forecast = try await service.reviewForecast()

        XCTAssertEqual(overview.newWordsUsed, large)
        XCTAssertEqual(overview.dailyNewLimit, large + 1)
        XCTAssertEqual(overview.learnedWords, large + 2)
        XCTAssertEqual(overview.dueWords, large + 3)
        XCTAssertEqual(overview.streakDays, large + 4)
        XCTAssertEqual(overview.flashcardRatings.again, large + 5)
        XCTAssertEqual(overview.flashcardRatings.hard, large + 6)
        XCTAssertEqual(overview.flashcardRatings.good, large + 7)
        XCTAssertEqual(overview.flashcardRatings.easy, large + 8)
        XCTAssertEqual(overview.spelling.correct, large + 9)
        XCTAssertEqual(overview.spelling.total, large + 10)
        XCTAssertEqual(forecast.overdueWords, large + 11)
        XCTAssertEqual(forecast.days.first?.dueWords, large + 12)
        XCTAssertEqual(forecast.rows.first?.dueWords, large + 12)
    }

    func testOldSessionCannotBorrowNewTokenForEitherEndpoint() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let stub = StatisticsResponseStub(
            overview: try statisticsJSON(statisticsOverviewJSON()),
            forecast: try statisticsJSON(statisticsForecastJSON())
        )
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try stub.handle(request)
        }
        let client = statisticsTestClient(harness, context: context, store: store)
        let oldService = StatisticsService(client: client)
        await store.setToken("account-b")
        context.advance()

        // 两个旧入口都必须在发出请求前取消；随后新服务应能正常使用新 token。
        let oldRequests: [() async throws -> Void] = [
            { _ = try await oldService.overview() },
            { _ = try await oldService.reviewForecast() }
        ]
        for request in oldRequests {
            do {
                try await request()
                XCTFail("旧统计服务不能借用新账号的 token")
            } catch is CancellationError {
                // 会话失效应表现为取消，而不是伪装成一次成功的空数据响应。
            } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        let newService = StatisticsService(client: client)
        _ = try await newService.overview()
        _ = try await newService.reviewForecast()
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testBothEndpointsPropagateHTTPFailureWithoutRetry() async throws {
        let payload: [String: Any] = ["code": "STATISTICS_UNAVAILABLE", "message": "统计暂不可用"]
        let response = try statisticsJSON(payload, status: 503)
        let harness = try NetworkTestHarness { _ in response }
        let service = StatisticsService(client: statisticsTestClient(harness))
        let requests: [() async throws -> Void] = [
            { _ = try await service.overview() },
            { _ = try await service.reviewForecast() }
        ]
        for request in requests {
            do {
                try await request()
                XCTFail("HTTP 失败不能返回默认统计")
            } catch APIError.http(let status, let code, let message) {
                XCTAssertEqual(status, 503)
                XCTAssertEqual(code, "STATISTICS_UNAVAILABLE")
                XCTAssertEqual(message, "统计暂不可用")
            } catch { XCTFail("应保留 HTTP 错误分类：\(error)") }
        }
        XCTAssertEqual(harness.requests.count, 2, "每个入口只发送一次，失败不能自行重试")
    }

    func testBothEndpointsPropagateMalformedJSONAndMissingRequiredFields() async throws {
        // 非法 JSON 检查语法错误，空对象检查缺少必填字段；两者都不能被当成空统计成功返回。
        let responses = [
            MockHTTPResponse(chunks: [Data("{not-json".utf8)]),
            try statisticsJSON([String: Any]())
        ]
        for response in responses {
            let harness = try NetworkTestHarness { _ in response }
            let service = StatisticsService(client: statisticsTestClient(harness))
            let requests: [() async throws -> Void] = [
                { _ = try await service.overview() },
                { _ = try await service.reviewForecast() }
            ]
            for request in requests {
                do {
                    try await request()
                    XCTFail("解码失败必须向调用者抛出")
                } catch APIError.decoding {
                    // 正确保留解码阶段，便于页面区分服务端响应格式错误与 HTTP 错误。
                } catch { XCTFail("应抛出解码错误：\(error)") }
            }
            XCTAssertEqual(harness.requests.count, 2)
        }
    }

    func testResponseStubRoutesConcurrentRequestsAndSupportsReplacement() async throws {
        let stub = StatisticsResponseStub(
            overview: try statisticsJSON(statisticsOverviewJSON(learnedWords: 101)),
            forecast: try statisticsJSON(statisticsForecastJSON(overdueWords: 11))
        )
        let harness = try NetworkTestHarness(handler: stub.handle)
        let service = StatisticsService(client: statisticsTestClient(harness))
        // 先声明预报再声明概览，并发请求到达顺序由调度器决定，桩只能按 endpoint 选择响应。
        async let firstForecast = service.reviewForecast()
        async let firstOverview = service.overview()
        let first = try await (firstOverview, firstForecast)
        XCTAssertEqual(first.0.learnedWords, 101)
        XCTAssertEqual(first.1.overdueWords, 11)

        // 等上一批请求完成后成对替换，页面模型测试也可以用相同接口模拟下一次刷新。
        stub.replace(overview: try statisticsJSON(statisticsOverviewJSON(learnedWords: 202)),
                     forecast: try statisticsJSON(statisticsForecastJSON(overdueWords: 22)))
        async let nextOverview = service.overview()
        async let nextForecast = service.reviewForecast()
        let next = try await (nextOverview, nextForecast)
        XCTAssertEqual(next.0.learnedWords, 202)
        XCTAssertEqual(next.1.overdueWords, 22)
        XCTAssertEqual(harness.requests.count, 4)
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 这里只构造服务器返回的 JSON；测试仍需经过真实 APIClient 和 MockURLProtocol，
/// 才能同时验证路径、鉴权以及客户端实际采用的解码规则。
func statisticsOverviewJSON(localDate: String = "2026-12-07", timezone: String = "Asia/Shanghai",
                            learnedWords: Int = 120, accuracy: Any = 0.75) -> [String: Any] {
    // 分开声明嵌套字典，使字段类型明确，也减少 Swift 编译器推断复杂表达式的负担。
    let ratings: [String: Any] = ["Again": 1, "Hard": 2, "Good": 3, "Easy": 4]
    let spelling: [String: Any] = ["total": 8, "correct": 6, "accuracy": accuracy]
    return [
        "localDate": localDate, "timezone": timezone,
        "newWordsUsed": 7, "dailyNewLimit": 20, "learnedWords": learnedWords,
        "dueWords": 15, "streakDays": 9,
        "flashcardRatings": ratings, "spelling": spelling
    ]
}

/// days 的排列顺序就是服务器给出的顺序；辅助方法不能提前排序或把积压加入每日数量。
func statisticsForecastJSON(localDate: String = "2026-12-07", timezone: String = "Asia/Shanghai",
                            overdueWords: Int = 5,
                            days: [[String: Any]] = [
                                ["localDate": "2026-12-07", "dueWords": 3],
                                ["localDate": "2026-12-08", "dueWords": 0],
                                ["localDate": "2026-12-09", "dueWords": 12]
                            ]) -> [String: Any] {
    ["localDate": localDate, "timezone": timezone, "overdueWords": overdueWords, "days": days]
}

/// 将字典变成网络响应字节，不在辅助方法中直接解码生产模型。
func statisticsJSON(_ value: Any, status: Int = 200) throws -> MockHTTPResponse {
    MockHTTPResponse(statusCode: status, chunks: [try JSONSerialization.data(withJSONObject: value)])
}

func statisticsTestClient(_ harness: NetworkTestHarness, context: SessionContext = SessionContext(),
                          store: InMemoryTokenStore = InMemoryTokenStore(token: "statistics-test-token")) -> APIClient {
    // harness 的地址自带 /api/v1，服务也会添加这个前缀，因此先移除两级以得到主机根目录。
    // 每次创建独立通知中心与默认会话，防止一次测试的鉴权事件影响另一次测试。
    APIClient(tokenStore: store, session: harness.session,
              baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
              notificationCenter: NotificationCenter(), sessionContext: context)
}

/// 概览与预报可以并发请求，不能用“第一个请求返回概览”的顺序脚本。
/// 两份响应的读取和成对替换都持有同一把锁，避免 URLSession 后台线程读到正在修改的状态。
final class StatisticsResponseStub {
    private let lock = NSLock()
    private var overview: MockHTTPResponse
    private var forecast: MockHTTPResponse

    init(overview: MockHTTPResponse, forecast: MockHTTPResponse) {
        self.overview = overview
        self.forecast = forecast
    }

    func replace(overview: MockHTTPResponse, forecast: MockHTTPResponse) {
        lock.lock()
        defer { lock.unlock() }
        self.overview = overview
        self.forecast = forecast
    }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        // 匹配完整路径而非最后一个路径片段，重复 /api/v1 等地址拼接错误也会立即暴露。
        switch request.url?.path {
        case "/api/v1/statistics/overview": return overview
        case "/api/v1/statistics/review-forecast": return forecast
        default:
            XCTFail("出现未配置的统计接口：\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return MockHTTPResponse(statusCode: 500)
        }
    }
}

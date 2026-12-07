import Foundation

/// 复用学习页的客户端，并绑定进入页面时的登录会话；换账号后旧页面不能借用新 token 读统计。
struct StatisticsService {
    let client: APIClient

    init(client: APIClient) { self.client = client.scopedToCurrentSession() }

    func overview() async throws -> StatisticsOverview {
        try await client.send(path: "api/v1/statistics/overview")
    }

    func reviewForecast() async throws -> StatisticsForecast {
        try await client.send(path: "api/v1/statistics/review-forecast")
    }
}

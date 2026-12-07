import Foundation
import Combine

/// 页面状态仅在 MainActor 修改；读取统计不会改动学习队列或提交任何练习成绩。
@MainActor
final class StatisticsModel: ObservableObject {
    @Published private(set) var snapshot: StatisticsSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private let service: StatisticsService

    // 一个任务组需要统一的返回类型；枚举保留两种响应的类型，不用 Any 或强制转换。
    private enum Response {
        case overview(StatisticsOverview)
        case forecast(StatisticsForecast)
    }

    init(service: StatisticsService) { self.service = service }

    func refresh() async {
        // 页面自动加载、下拉刷新和重试共用入口；已有请求时不再发起第二组请求。
        guard !isLoading, !Task.isCancelled else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            // 与 Web 的 Promise.all 对齐：并行读取，但只有全部成功才发布一个完整快照。
            // 按完成顺序接收结果，避免预报已经失败却还在等待挂起的概览；任一失败就取消另一请求。
            let service = service
            let next = try await withThrowingTaskGroup(of: Response.self, returning: StatisticsSnapshot.self) { group in
                defer { group.cancelAll() }
                group.addTask { .overview(try await service.overview()) }
                group.addTask { .forecast(try await service.reviewForecast()) }
                var overview: StatisticsOverview?
                var forecast: StatisticsForecast?
                for try await response in group {
                    switch response {
                    case .overview(let value): overview = value
                    case .forecast(let value): forecast = value
                    }
                }
                // 固定的两个任务应各返回一份响应；仍显式解包，避免以后改动任务时意外发布半份数据。
                guard let overview, let forecast else { throw APIError.invalidResponse }
                return StatisticsSnapshot(overview: overview, forecast: forecast)
            }
            try Task.checkCancellation()
            snapshot = next
        } catch is CancellationError {
            // 返回学习页或会话失效属于正常取消，不显示“加载失败”，也不应用半份数据。
        } catch {
            let prefix = snapshot == nil
                ? "统计加载失败，请重试："
                : "统计刷新失败，以下仍为上次成功加载的数据："
            errorMessage = prefix + error.localizedDescription
        }
    }
}

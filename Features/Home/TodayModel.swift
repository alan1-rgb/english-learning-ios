import Foundation
import Combine

/// 首页摘要与学习队列分别保存，返回首页刷新时不会覆盖正在翻看的卡片。
@MainActor
final class TodayModel: ObservableObject {
    @Published private(set) var queue: StudyQueue?
    @Published private(set) var dueCount = 0
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    // nil 表示尚未成功读到统计；不能用 0 冒充服务端确认的“连续学习 0 天”。
    @Published private(set) var streakDays: Int?

    private let service: StudyService
    private let statisticsService: StatisticsService
    private var streakGeneration = UUID()
    private var streakTask: Task<Void, Never>?

    init(service: StudyService) {
        self.service = service
        // 初始化时绑定统计请求的登录会话，避免旧首页在换账号后才绑定到新账号。
        statisticsService = StatisticsService(client: service.client)
    }

    /// 连续天数独立刷新：统计失败或取消不能改动学习队列、到期数、加载状态和错误提示。
    func refreshStreak() async {
        guard !Task.isCancelled else { return }
        streakTask?.cancel()
        let current = UUID()
        streakGeneration = current
        let task = Task {
            do {
                try Task.checkCancellation()
                let overview = try await statisticsService.overview()
                try Task.checkCancellation()
                guard streakGeneration == current else { return }
                streakDays = overview.streakDays
            } catch {
                // 统计卡片是独立摘要：失败时保留上次成功值，首次失败保持 nil，下一次进入可重试。
                // 不把取消当成错误，也不让统计故障遮住本来可用的今日学习摘要。
            }
        }
        streakTask = task
        // SwiftUI 离页会取消调用方任务；显式转发取消，终止这次单独创建的网络任务。
        await withTaskCancellationHandler(operation: {
            await task.value
        }, onCancel: {
            task.cancel()
        })
        // 旧刷新结束时，不能把同账号快速重入后保存的新任务引用清空。
        if streakGeneration == current { streakTask = nil }
    }

    /// 设置页复用首页的客户端配置和凭据；进入时创建服务并绑定当前会话，不另建 Keychain。
    var settingsService: SettingsService { SettingsService(client: service.client) }

    var dueCountText: String {
        dueCount >= StudyService.pageLimit ? "\(StudyService.pageLimit)+" : String(dueCount)
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // 两个只读接口可同时请求；都成功后一次性更新，避免把新额度和旧到期数拼在一起。
            async let queueRequest = service.queue()
            async let dueRequest = service.due()
            let (queue, due) = try await (queueRequest, dueRequest)
            try Task.checkCancellation()
            self.queue = queue
            dueCount = due.items.count
        } catch is CancellationError {
            // Tab 切换可取消首页读取；保留已有摘要，下一次进入会重新读取。
        } catch {
            errorMessage = "今日学习加载失败，请重试。"
        }
    }
}

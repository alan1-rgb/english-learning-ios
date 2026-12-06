import Foundation
import Combine

/// 列表、详情和历史共用这份完成记录，让一次成功提交同时更新三个页面。
@MainActor
final class SpeakingTasksModel: ObservableObject {
    @Published private(set) var tasks: [SpeakingTask] = []
    @Published private(set) var history: [SpeakingTaskCompletion] = []
    @Published private(set) var hasLoadedTasks = false
    @Published private(set) var hasLoadedHistory = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingHistory = false
    @Published private(set) var tasksError: String?
    @Published private(set) var historyError: String?
    let service: SpeakingTasksService
    private var confirmed: [String: SpeakingTaskCompletion] = [:]
    private var details: [String: SpeakingTaskDetailModel] = [:]
    private var historyRefresh: Task<Void, Never>?

    init(service: SpeakingTasksService) { self.service = service }

    var categories: [SpeakingTaskCategory] {
        SpeakingTaskCategory.group(tasks: tasks, completions: history, historyLoaded: hasLoadedHistory)
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        tasksError = nil
        defer { isLoading = false }
        do {
            let loaded = try await service.tasks()
            try Task.checkCancellation()
            tasks = loaded
            hasLoadedTasks = true
        } catch is CancellationError {
            return
        } catch {
            // 目录和历史分别显示错误：其中一个接口失败，不影响另一个接口的已有内容。
            tasksError = "口语任务加载失败：\(error.localizedDescription)"
        }
        await refreshHistory()
    }

    func refreshHistory() async {
        // 列表和历史页等待同一个短请求，不让第二个页面在加载中直接返回。
        // Task 由模块持有，不随某个页面的 .task 取消；列表离页也不会把历史页的加载一起取消。
        // 网络层仍有请求超时与会话隔离，旧账号的迟到响应不能写入新账号页面。
        if let refresh = historyRefresh {
            await refresh.value
            return
        }
        let refresh = Task { await fetchHistory() }
        historyRefresh = refresh
        await refresh.value
        historyRefresh = nil
    }

    private func fetchHistory() async {
        isLoadingHistory = true
        historyError = nil
        defer { isLoadingHistory = false }
        do {
            let loaded = try await service.completions()
            try Task.checkCancellation()
            // GET 可能在 POST 前开始、POST 后才返回。保留尚未被 GET 确认的回执，避免次数倒退。
            // GET 已包含的回执可以移出临时字典；服务端没有删除完成记录的操作。
            history = SpeakingTaskHistory.sorted(Array(confirmed.values) + loaded)
            for record in loaded { confirmed.removeValue(forKey: record.id) }
            hasLoadedHistory = true
        } catch is CancellationError {
            // 会话失效等取消不清空已有记录；当前账号的页面由上层登录流程销毁。
        } catch {
            historyError = "完成历史加载失败，已有记录和次数可能尚未更新：\(error.localizedDescription)"
        }
    }

    func accept(_ completion: SpeakingTaskCompletion) {
        confirmed[completion.id] = completion
        history = SpeakingTaskHistory.sorted([completion] + history)
    }

    /// 返回列表再进入同一任务时沿用草稿与待确认请求，不因为视图重建而丢失幂等键。
    /// 缓存只活在当前口语模块中；弱引用回调避免列表和详情相互持有，导致无法释放。
    func detail(for task: SpeakingTask) -> SpeakingTaskDetailModel {
        if let detail = details[task.id] { return detail }
        let detail = SpeakingTaskDetailModel(task: task, service: service) { [weak self] completion in
            self?.accept(completion)
        }
        details[task.id] = detail
        return detail
    }
}

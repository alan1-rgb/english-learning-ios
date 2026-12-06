import Foundation
import Combine

/// 一次练习对应一个请求快照。断网重试发送同一快照；新练习才生成新的幂等键。
@MainActor
final class SpeakingTaskDetailModel: ObservableObject {
    private struct PendingCompletion {
        let body: SpeakingTaskCompletionRequest
        let key: UUID
    }

    @Published private(set) var task: SpeakingTask
    @Published private(set) var selfRating = 3
    @Published private(set) var reflection = ""
    @Published private(set) var isSubmitting = false
    @Published private(set) var isLoading = false
    @Published private(set) var hasPendingCompletion = false
    @Published private(set) var requiresRefresh = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var notice: String?
    let service: SpeakingTasksService
    private var pending: PendingCompletion?
    private let onCompletion: (SpeakingTaskCompletion) -> Void

    init(task: SpeakingTask, service: SpeakingTasksService,
         onCompletion: @escaping (SpeakingTaskCompletion) -> Void) {
        self.task = task
        self.service = service
        self.onCompletion = onCompletion
    }

    var canRefresh: Bool { !isLoading && !isSubmitting && pending == nil }
    var canEdit: Bool { canRefresh && !requiresRefresh }
    var reflectionLength: Int { reflection.utf16.count }
    var canSubmit: Bool { canEdit && request.isValid }
    private var request: SpeakingTaskCompletionRequest {
        SpeakingTaskCompletionRequest(templateVersion: task.version, selfRating: selfRating, reflection: reflection)
    }

    func updateRating(_ value: Int) {
        guard canEdit else { return }
        selfRating = value
    }

    func updateReflection(_ value: String) {
        guard canEdit else { return }
        reflection = value
    }

    func refresh() async {
        guard canRefresh else { return }
        await fetchTask()
    }

    private func fetchTask() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // 后端没有单个任务 GET；从完整目录中按 ID 选取，不能把标题当作身份。
            let tasks = try await service.tasks()
            try Task.checkCancellation()
            guard let loaded = tasks.first(where: { $0.id == task.id }) else {
                requiresRefresh = true
                errorMessage = "此口语任务已不可用，请返回任务列表刷新。"
                return
            }
            if loaded.version != task.version {
                selfRating = 3
                reflection = ""
                notice = "任务已更新，请阅读最新场景与目标后重新练习。"
            }
            task = loaded
            requiresRefresh = false
        } catch is CancellationError {
            // 冲突后若刷新被取消，仍保留 requiresRefresh，禁止继续提交旧版本。
        } catch {
            errorMessage = "任务刷新失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    func submit() async -> Bool {
        guard canSubmit else { return false }
        let submission = PendingCompletion(body: request, key: UUID())
        pending = submission
        hasPendingCompletion = true
        return await send(submission)
    }

    @discardableResult
    func retryPending() async -> Bool {
        guard !isSubmitting, !isLoading, let pending = pending else { return false }
        return await send(pending)
    }

    private func send(_ submission: PendingCompletion) async -> Bool {
        // 在第一个 await 前上锁，两个相邻点击创建的 Task 也只能发出一个请求。
        isSubmitting = true
        errorMessage = nil
        notice = nil
        defer { isSubmitting = false }
        do {
            let completion = try await service.complete(taskId: task.id, body: submission.body, key: submission.key)
            clearPending()
            // 使用服务端回执立即合并历史，不等待第二次 GET，也不自行构造完成记录。
            onCompletion(completion)
            reflection = ""
            selfRating = 3
            notice = "已保存本次口语练习。自评由你填写，不是自动评分。"
            return true
        } catch APIError.http(statusCode: 409, code: _, message: _) {
            // 后端用同一个 IDEMPOTENCY_CONFLICT 表示键内容冲突和模板版本变化。
            // 两种情况都已明确拒绝写入：清理旧快照，刷新模板，让用户确认内容后重新开始。
            clearPending()
            requiresRefresh = true
            selfRating = 3
            reflection = ""
            notice = "请求内容或任务版本已改变，请阅读最新任务后重新开始。"
            await fetchTask()
            return false
        } catch APIError.http(let status, _, let message) where (400..<500).contains(status) {
            clearPending()
            // 404 表示模板已移除，不能继续对这个旧模板提交。
            if status == 404 { requiresRefresh = true }
            errorMessage = message ?? "本次完成记录未保存，请检查输入或重新登录后重试。"
            return false
        } catch {
            // 网络中断、取消、5xx 或损坏的成功响应都可能发生在服务端已保存之后。
            // 保留原版本、自评、笔记与键，并锁住编辑，避免不确定时新增第二条完成记录。
            errorMessage = "尚未确认本次保存：\(error.localizedDescription)。请重试保存本次完成记录。"
            return false
        }
    }

    private func clearPending() {
        pending = nil
        hasPendingCompletion = false
    }
}

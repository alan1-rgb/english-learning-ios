import Foundation
import Combine

/// 页面只收集答案和展示服务器结果，不持有标准答案，也不在本地判分。
@MainActor
final class GrammarDetailModel: ObservableObject {
    private struct PendingAttempt {
        let exerciseId: String
        let answer: String
        let version: Int
        let key: UUID
    }

    @Published private(set) var point: GrammarPoint?
    @Published private(set) var answers: [String: String] = [:]
    @Published private(set) var selectedTokens: [String: [Int]] = [:]
    @Published private(set) var results: [String: GrammarAttempt] = [:]
    @Published private(set) var isLoading = false
    @Published private(set) var submittingId: String?
    @Published private(set) var pendingExerciseId: String?
    @Published private(set) var requiresRefresh = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var notice: String?
    private let pointId: String
    private let service: GrammarService
    private var pending: PendingAttempt?

    init(pointId: String, service: GrammarService) {
        self.pointId = pointId
        self.service = service
    }

    var canRefresh: Bool { !isLoading && submittingId == nil && pending == nil }
    var canEdit: Bool { canRefresh && !requiresRefresh && point != nil }

    func loadIfNeeded() async {
        guard point == nil || requiresRefresh else { return }
        await refresh()
    }

    func refresh() async {
        guard canRefresh else { return }
        await fetchPoint()
    }

    private func fetchPoint() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            var loaded = try await service.point(id: pointId)
            try Task.checkCancellation()
            for index in loaded.exercises.indices {
                loaded.exercises[index].history = GrammarHistory.recent(loaded.exercises[index].history)
            }
            // 只有版本未变的题目才能保留草稿和结果，避免把旧题答案误交给新题。
            let unchanged = Set(loaded.exercises.filter { exercise in
                point?.exercises.contains(where: { $0.id == exercise.id && $0.version == exercise.version }) == true
            }.map(\.id))
            answers = answers.filter { unchanged.contains($0.key) }
            selectedTokens = selectedTokens.filter { unchanged.contains($0.key) }
            results = results.filter { unchanged.contains($0.key) }
            point = loaded
            requiresRefresh = false
        } catch is CancellationError {
            // 冲突后的刷新若被取消，requiresRefresh 仍为 true，重新进入后必须先取新题。
        } catch {
            errorMessage = "语法详情加载失败：\(error.localizedDescription)"
        }
    }

    func updateAnswer(_ answer: String, exerciseId: String) {
        guard canEdit else { return }
        // 对齐 Web 的 v-model：手工编辑只改变提交文本，保留已经点选的词块索引。
        // 再点一个未选词块时，appendToken 会按完整点击顺序重新拼句并覆盖手工文本。
        answers[exerciseId] = answer
    }

    /// 对齐 Web 的 resetOrder：只有显式清空才同时重置词块和答案，随后可从头点选。
    /// 与其他编辑共用 canEdit，提交中或结果待确认时不能改动被冻结的答案。
    func resetOrder(exerciseId: String) {
        guard canEdit, exercise(exerciseId)?.type == "ORDER" else { return }
        selectedTokens[exerciseId] = []
        answers[exerciseId] = ""
    }

    /// 词块按索引识别，即使句子有两个相同单词也能各选一次；完整答案仍允许手工编辑。
    func appendToken(at index: Int, exerciseId: String) {
        guard canEdit, let exercise = exercise(exerciseId), exercise.type == "ORDER",
              exercise.options.indices.contains(index) else { return }
        var indices = selectedTokens[exerciseId] ?? []
        guard !indices.contains(index) else { return }
        indices.append(index)
        selectedTokens[exerciseId] = indices
        answers[exerciseId] = indices.map { exercise.options[$0] }.joined(separator: " ")
    }

    func canSubmit(_ exerciseId: String) -> Bool {
        guard canEdit, let exercise = exercise(exerciseId) else { return false }
        let answer = answers[exerciseId] ?? ""
        // 对齐服务端输入上限，只检查可提交性，不尝试复刻服务端的答案标准化或判分规则。
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              answer.utf16.count <= 1_000, answer.utf8.count <= 4_000 else { return false }
        return exercise.type != "CHOICE" || exercise.options.contains(answer)
    }

    /// true 只表示成功拿到 Attempt；调用方据此刷新个人汇总，不能自己累加首答次数。
    func submit(exerciseId: String) async -> Bool {
        guard canSubmit(exerciseId), let exercise = exercise(exerciseId) else { return false }
        let attempt = PendingAttempt(exerciseId: exerciseId, answer: answers[exerciseId] ?? "",
                                     version: exercise.version, key: UUID())
        pending = attempt
        pendingExerciseId = exerciseId
        return await send(attempt)
    }

    func retryPending() async -> Bool {
        guard submittingId == nil, !isLoading, let pending = pending else { return false }
        return await send(pending)
    }

    private func send(_ attempt: PendingAttempt) async -> Bool {
        // 在第一次 await 前上锁：两个相邻点击产生的 Task 也不能发送两份 POST。
        submittingId = attempt.exerciseId
        errorMessage = nil
        notice = nil
        defer { submittingId = nil }
        do {
            let result = try await service.submit(exerciseId: attempt.exerciseId, answer: attempt.answer,
                                                  version: attempt.version, key: attempt.key)
            results[attempt.exerciseId] = result
            if let index = point?.exercises.firstIndex(where: { $0.id == attempt.exerciseId }) {
                var history = point?.exercises[index].history ?? []
                history.insert(result, at: 0)
                point?.exercises[index].history = GrammarHistory.recent(history)
            }
            clearPending()
            return true
        } catch APIError.http(statusCode: 409, code: _, message: _) {
            clearPending()
            requiresRefresh = true
            answers = [:]
            selectedTokens = [:]
            results = [:]
            notice = "题目已更新，请阅读最新题目后重新作答。"
            // 即便 GET 失败也禁止提交旧题；用户可用页面上的重试加载按钮恢复。
            await fetchPoint()
            return false
        } catch APIError.http(let status, _, let message) where status == 400 || status == 404 {
            clearPending()
            errorMessage = message ?? "本次答案未保存，请检查题目和输入后重试。"
            return false
        } catch {
            // 断网、取消或响应损坏时，服务器可能已记分。锁定草稿并保留原键供确认，避免重复计分。
            errorMessage = "尚未确认本次提交：\(error.localizedDescription)。请确认上次提交。"
            return false
        }
    }

    private func exercise(_ id: String) -> GrammarExercise? {
        point?.exercises.first { $0.id == id }
    }

    private func clearPending() {
        pending = nil
        pendingExerciseId = nil
    }
}

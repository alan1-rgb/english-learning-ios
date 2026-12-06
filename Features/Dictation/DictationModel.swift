import Combine
import Foundation

/// 页面状态与声音分开，提交与汇总测试只需要 mock 网络，不需要系统音频设备。
@MainActor
final class DictationModel: ObservableObject {
    @Published private(set) var sentenceIndex = 0
    @Published private(set) var answer = ""
    @Published private(set) var result: DictationAttempt?
    @Published private(set) var isSubmitting = false
    @Published private(set) var pending: DictationSubmission?
    @Published private(set) var errorMessage: String?
    @Published private(set) var history: [DictationAttempt] = []
    @Published private(set) var hasLoadedHistory = false
    @Published private(set) var isLoadingHistory = false
    @Published private(set) var historyError: String?
    @Published private(set) var summary: DictationSummary?
    @Published private(set) var isLoadingSummary = false
    @Published private(set) var summaryError: String?

    let lesson: LessonDetail
    private let service: DictationService
    private var historyGeneration = UUID()
    private var summaryGeneration = UUID()

    init(lesson: LessonDetail, service: DictationService) {
        self.lesson = lesson
        self.service = service
    }

    var sentence: LessonSentence? {
        guard lesson.sentences.indices.contains(sentenceIndex) else { return nil }
        return lesson.sentences[sentenceIndex]
    }

    var canEdit: Bool { !isSubmitting && pending == nil && result == nil }
    var canSelect: Bool { !isSubmitting && pending == nil }
    var canSubmit: Bool {
        canEdit && sentence != nil && (1...100).contains(lesson.version)
            && (0...199).contains(sentenceIndex) && DictationAnswer.isValid(answer)
    }

    func updateAnswer(_ value: String) {
        guard canEdit else { return }
        answer = value
        errorMessage = nil
    }

    func selectSentence(_ index: Int) {
        guard canSelect, lesson.sentences.indices.contains(index), index < 200 else { return }
        sentenceIndex = index
        resetAnswer()
    }

    func retrySentence() {
        guard canSelect else { return }
        resetAnswer()
    }

    private func resetAnswer() {
        // 新一轮答题不保留上次参考原文；新 UUID 等真正点击提交时才生成。
        answer = ""
        result = nil
        pending = nil
        errorMessage = nil
    }

    func submit() async {
        guard !isSubmitting else { return }
        if pending == nil {
            guard canSubmit else { return }
            pending = DictationSubmission(contentVersion: lesson.version, sentenceIndex: sentenceIndex, answer: answer)
        }
        guard let submission = pending else { return }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            let attempt = try await service.submit(lessonId: lesson.id, submission: submission)
            try Task.checkCancellation()
            guard attempt.contentVersion == submission.body.contentVersion,
                  attempt.sentenceIndex == submission.body.sentenceIndex else {
                throw APIError.invalidResponse
            }
            // 判分全部来自服务端；不要比较本地文本，也不要从历史推算 firstAttempt。
            result = attempt
            pending = nil
            historyGeneration = UUID()
            isLoadingHistory = false
            history.removeAll { $0.id == attempt.id }
            history.insert(attempt, at: 0)
            // 提交后的 GET 重读权威统计。局部刷新失败不会抹掉已保存的本次结果。
            async let historyRefresh: Void = loadHistory()
            async let summaryRefresh: Void = loadSummary()
            _ = await (historyRefresh, summaryRefresh)
        } catch {
            if case APIError.http(let status, let code, _) = error,
               status == 409, code == "IDEMPOTENCY_CONFLICT" {
                resetAnswer()
                errorMessage = "本次请求编号与已有作答冲突，已重新开始。请重新输入答案后提交。"
            } else if case APIError.http(let status, _, _) = error, (400...499).contains(status), status != 408, status != 429 {
                // 明确拒绝写入时恢复编辑，保留文字供修改；其他 409 不冒充幂等冲突。
                pending = nil
                errorMessage = "提交失败：\(error.localizedDescription)"
            } else {
                // 超时、断线、5xx 或坏响应不能证明未保存；锁住参数，显式重试使用同一个 UUID。
                errorMessage = "本次提交尚未确认。请重试提交，将使用原答案和请求编号，避免重复计数。"
            }
        }
    }

    func loadHistory() async {
        historyGeneration = UUID()
        let request = historyGeneration
        isLoadingHistory = true
        historyError = nil
        defer { if request == historyGeneration { isLoadingHistory = false } }
        do {
            let attempts = try await service.history(lessonId: lesson.id)
            try Task.checkCancellation()
            guard request == historyGeneration else { return }
            // 服务端已按新到旧排序；保留各 contentVersion，不把旧版历史误标成当前课文。
            history = attempts
            hasLoadedHistory = true
        } catch is CancellationError {
        } catch {
            guard request == historyGeneration else { return }
            historyError = "历史加载失败，请重试。"
        }
    }

    func loadSummary() async {
        summaryGeneration = UUID()
        let request = summaryGeneration
        isLoadingSummary = true
        summaryError = nil
        defer { if request == summaryGeneration { isLoadingSummary = false } }
        do {
            let value = try await service.summary()
            try Task.checkCancellation()
            guard request == summaryGeneration else { return }
            summary = value
        } catch is CancellationError {
        } catch {
            guard request == summaryGeneration else { return }
            summaryError = "听写统计加载失败，请重试。"
        }
    }
}

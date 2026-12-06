import Foundation
import Combine

/// 学习状态独立于视图生命周期：切换 Tab 不丢当前卡，提交只锁评分按钮，不替换整张卡片。
@MainActor
final class StudyModel: ObservableObject {
    enum Scope: String, CaseIterable {
        case all = "今日学习"
        case due = "到期复习"
    }

    /// 这是一次逻辑评分，不是一次 HTTP 尝试；失败后保留它才能安全重试。
    private struct PendingReview {
        let body: StudyReviewRequest
        let key: UUID
    }

    @Published private(set) var scope: Scope = .all
    @Published private(set) var cards: [StudyCard] = []
    @Published private(set) var completedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var isFlipped = false
    @Published private(set) var isLoading = false
    @Published private(set) var isPreparingCard = false
    @Published private(set) var isSubmitting = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var schedulingEnabled = true
    @Published private(set) var word: StudyWord?
    @Published private(set) var preview: StudyPreview?
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasPendingReview = false

    private let service: StudyService
    private let sessionContext: SessionContext
    private let sessionIdentifier: UUID
    private var pending: PendingReview?
    private var needsMoreQueue = false

    init(service: StudyService, sessionContext: SessionContext = .shared) {
        self.service = service
        self.sessionContext = sessionContext
        sessionIdentifier = sessionContext.identifier
    }

    var currentCard: StudyCard? { cards.first }
    var isComplete: Bool { hasLoaded && cards.isEmpty && !isLoading && !needsMoreQueue }
    var canRate: Bool {
        isFlipped && currentCard != nil && word != nil && preview != nil && schedulingEnabled
            && !isSubmitting && !isLoading && !isPreparingCard && pending == nil
    }
    var canReload: Bool { !isLoading && !isSubmitting && !isPreparingCard && pending == nil }
    private var isCurrentSession: Bool { sessionContext.identifier == sessionIdentifier }

    /// 首页先同步选好范围再切 Tab，避免页面的自动加载抢先发出另一个范围的请求。
    /// 同范围的未完成学习保持原卡；待确认答案也不能被入口按钮覆盖。
    func open(scope: Scope) {
        guard canReload, isCurrentSession, self.scope != scope || isComplete else { return }
        self.scope = scope
        cards = []
        completedCount = 0
        totalCount = 0
        hasLoaded = false
        needsMoreQueue = false
        errorMessage = nil
        resetCard()
    }

    func loadIfNeeded() async {
        if !hasLoaded {
            await load(scope: scope)
        } else if currentCard != nil && (word == nil || (schedulingEnabled && preview == nil)) {
            // 首次进入后立即切 Tab 可能取消详情请求；返回时补齐，不能停在永久“正在读取”。
            await retryCard()
        }
    }

    /// 刷新或切换范围才重置本轮进度；待确认评分不能被刷新丢掉。
    func load(scope: Scope) async {
        guard canReload, isCurrentSession else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let queue = try await fetchQueue(scope: scope)
            try Task.checkCancellation()
            guard isCurrentSession else { return }
            self.scope = scope
            cards = queue.items
            completedCount = 0
            totalCount = cards.count
            schedulingEnabled = queue.schedulingEnabled
            needsMoreQueue = false
            hasLoaded = true
            resetCard()
            await prepareCard()
        } catch is CancellationError {
            // 被取消的初次加载不会设置 hasLoaded，返回页面时可以再次尝试。
        } catch {
            errorMessage = "学习队列加载失败，请重试。"
        }
    }

    func flip() {
        guard currentCard != nil else { return }
        // 请求期间仍可翻看内容；评分锁只控制 canRate，不控制卡片本身。
        isFlipped.toggle()
    }

    func rate(_ rating: StudyRating) async {
        guard canRate, isCurrentSession, let card = currentCard, let preview = preview else { return }
        pending = PendingReview(
            body: StudyReviewRequest(wordId: card.wordId, expectedVersion: preview.version, rating: rating),
            key: UUID()
        )
        hasPendingReview = true
        await sendPending()
    }

    func retryReview() async {
        guard pending != nil, !isSubmitting, isCurrentSession else { return }
        await sendPending()
    }

    func retryCard() async {
        guard canReload, currentCard != nil, isCurrentSession else { return }
        await prepareCard()
    }

    /// 每批最多 100 项。只有把后续队列成功读空，才把“这一批用完”变成完成态。
    func loadMore() async {
        guard needsMoreQueue, !isLoading, isCurrentSession else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let queue = try await fetchQueue(scope: scope)
            try Task.checkCancellation()
            guard isCurrentSession else { return }
            cards = queue.items
            totalCount += cards.count
            schedulingEnabled = queue.schedulingEnabled
            needsMoreQueue = false
            resetCard()
            await prepareCard()
        } catch is CancellationError {
        } catch {
            errorMessage = "本批评分已保存，后续队列读取失败，请重试。"
        }
    }

    private func fetchQueue(scope: Scope) async throws -> StudyQueue {
        if scope == .due { return try await service.due() }
        return try await service.queue()
    }

    private func resetCard() {
        isFlipped = false
        word = nil
        preview = nil
    }

    private func prepareCard() async {
        guard let card = currentCard, isCurrentSession else { return }
        isPreparingCard = true
        errorMessage = nil
        defer { isPreparingCard = false }
        do {
            // 详情与间隔并行读取；卡片已经可见，不用全屏加载态覆盖下一张正面。
            async let wordRequest = service.word(wordId: card.wordId)
            async let previewRequest = fetchPreview(for: card)
            let (word, preview) = try await (wordRequest, previewRequest)
            try Task.checkCancellation()
            guard isCurrentSession, currentCard?.wordId == card.wordId else { return }
            guard word.id == card.wordId, preview == nil || preview?.wordId == card.wordId else {
                throw APIError.invalidResponse
            }
            self.word = word
            self.preview = preview
        } catch is CancellationError {
        } catch {
            errorMessage = "词条或评分间隔加载失败，请重试。"
        }
    }

    private func fetchPreview(for card: StudyCard) async throws -> StudyPreview? {
        // 对齐 Web：调度关闭仍可浏览词详情，但不发送一定会失败的预览请求。
        guard schedulingEnabled else { return nil }
        return try await service.preview(wordId: card.wordId)
    }

    private func sendPending() async {
        guard let request = pending, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        do {
            let result = try await service.review(request.body, idempotencyKey: request.key)
            try Task.checkCancellation()
            guard isCurrentSession else { isSubmitting = false; return }
            guard result.wordId == request.body.wordId, result.rating == request.body.rating,
                  result.version > request.body.expectedVersion else {
                throw APIError.invalidResponse
            }
            pending = nil
            hasPendingReview = false
            completedCount += 1
            cards.removeFirst()
            resetCard()
            isSubmitting = false
            // 只有服务器确认成功才移走卡片；最后一张后重读队列，覆盖超过 100 张的到期任务。
            if cards.isEmpty {
                needsMoreQueue = true
                await loadMore()
            } else {
                await prepareCard()
            }
        } catch {
            isSubmitting = false
            guard isCurrentSession else { return }
            if case APIError.http(let status, let code, _) = error {
                if status == 409 || status == 404 {
                    // 旧版本已无效，不能继续重试；刷新队列，并要求用户重新翻面确认评分。
                    pending = nil
                    hasPendingReview = false
                    preview = nil
                    await load(scope: scope)
                    // 加载失败的提示优先保留，不能声称队列刷新成功。
                    if errorMessage == nil {
                        errorMessage = code == "CARD_VERSION_CONFLICT"
                            ? "卡片已在其他页面更新，已刷新卡片和间隔。请重新确认后再评级。"
                            : "卡片状态已改变，已刷新学习队列。"
                    }
                    return
                }
                if status == 400 {
                    pending = nil
                    hasPendingReview = false
                    errorMessage = "评分参数无效，请刷新卡片后重试。"
                    return
                }
            }
            // 网络断开、5xx、取消、无法解码成功响应，都不能证明服务器未保存。
            // 原请求和 UUID 一起保留；用户只能重试原提交，不能换个评分制造第二次写入。
            errorMessage = "本次提交尚待确认。重试会保留原答案与请求编号，已经保存的评级不会重复计算。"
        }
    }
}

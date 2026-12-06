import Combine
import Foundation

/// 页面模型负责取题和配置；纯配对规则交给 MatchingGame。没有持久化或成绩上传行为。
@MainActor
final class MatchingModel: ObservableObject {
    @Published private(set) var source: MatchingSource = .today
    @Published private(set) var count = 10
    @Published private(set) var bookID: String?
    @Published private(set) var books: [Wordbook] = []
    @Published private(set) var isLoadingBooks = false
    @Published private(set) var hasLoadedBooks = false
    @Published private(set) var booksError: String?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var notice: String?
    @Published private(set) var game: MatchingGame?

    private let service: MatchingService
    private let now: () -> TimeInterval
    private let sessionContext: SessionContext
    private let sessionIdentifier: UUID
    private var roundGeneration = UUID()
    private var booksGeneration = UUID()

    init(service: MatchingService, sessionContext: SessionContext = .shared,
         now: (() -> TimeInterval)? = nil) {
        self.service = service
        self.sessionContext = sessionContext
        sessionIdentifier = sessionContext.identifier
        // ContinuousClock 是 iOS 16 自带的单调时钟：不受校时影响，设备休眠时也继续走时。
        // 相对模型创建时刻换算为秒，不需要保存绝对日期；测试可注入手动推进的时钟。
        let clock = ContinuousClock()
        let origin = clock.now
        self.now = now ?? {
            let elapsed = origin.duration(to: clock.now).components
            return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1_000_000_000_000_000_000
        }
    }

    var canConfigure: Bool { !isLoading && (game == nil || game?.isComplete == true) }
    var canStart: Bool {
        !isLoading && sessionContext.identifier == sessionIdentifier
            && (source != .book || (!isLoadingBooks && books.contains { $0.id == bookID }))
    }
    var timeText: String { game?.timeText(at: now()) ?? "00:00" }

    func changeSource(_ source: MatchingSource) {
        guard ensureCurrentSession(), canConfigure, self.source != source else { return }
        self.source = source
        clearRound()
    }

    func changeCount(_ count: Int) {
        guard ensureCurrentSession(), canConfigure, MatchingService.counts.contains(count), self.count != count else { return }
        self.count = count
        clearRound()
    }

    func changeBook(_ id: String?) {
        guard ensureCurrentSession(), canConfigure, id == nil || books.contains(where: { $0.id == id }) else { return }
        bookID = id
        clearRound()
    }

    func loadBooks() async {
        guard !Task.isCancelled, ensureCurrentSession(), canConfigure else { return }
        // 快速切回词书来源时，新读取接管旧读取；不能因旧任务尚未完成取消就永久跳过列表加载。
        booksGeneration = UUID()
        let generation = booksGeneration
        isLoadingBooks = true
        booksError = nil
        defer { if generation == booksGeneration { isLoadingBooks = false } }
        do {
            let result = try await service.books()
            try Task.checkCancellation()
            guard generation == booksGeneration, ensureCurrentSession() else { return }
            books = result
            hasLoadedBooks = true
            // 保留仍存在的选择，否则默认选第一本；空列表必须保持 nil，不能发送上次账号的 ID。
            if !books.contains(where: { $0.id == bookID }) { bookID = books.first?.id }
        } catch is CancellationError {
        } catch {
            guard generation == booksGeneration, ensureCurrentSession() else { return }
            booksError = "词书加载失败，请重试。"
        }
    }

    func startRound() async {
        // 点击后的 Task 可能直到离页才被调度；已取消的任务不能清空用户后来新开的局。
        guard !Task.isCancelled, ensureCurrentSession(), canStart else { return }
        clearRound()
        let generation = roundGeneration
        isLoading = true
        defer { if generation == roundGeneration { isLoading = false } }
        do {
            let result = try await service.round(source: source, count: count, bookId: source == .book ? bookID : nil)
            try Task.checkCancellation()
            guard generation == roundGeneration, ensureCurrentSession() else { return }
            if result.items.isEmpty {
                // 后端不足 8 个时不返回题目，不能伪造空局完成或从其他来源补齐。
                notice = "当前来源只有 \(result.availableCount) 个可配对词，至少需要 8 个。请更换来源或补充词汇。"
                return
            }
            if result.availableCount < result.requestedCount {
                notice = "请求 \(result.requestedCount) 个，当前可用 \(result.availableCount) 个，本局按实际 \(result.items.count) 对开始。"
            }
            game = MatchingGame(items: result.items, startedAt: now())
        } catch is CancellationError {
            // 用户离页、请求被取消或账号变化都不是一次配对失败，不增加错误次数。
        } catch {
            guard generation == roundGeneration, ensureCurrentSession() else { return }
            errorMessage = "取题失败：\(error.localizedDescription)"
        }
    }

    func selectWord(_ id: String) {
        guard ensureCurrentSession(), !isLoading else { return }
        game?.selectWord(id, at: now())
    }

    func selectMeaning(_ id: String) {
        guard ensureCurrentSession(), !isLoading else { return }
        game?.selectMeaning(id, at: now())
    }

    func clearMismatch(id: UUID) {
        guard ensureCurrentSession() else { return }
        game?.clearMismatch(id: id)
    }

    func endRound() {
        guard ensureCurrentSession(), !isLoading else { return }
        clearRound()
    }

    func leave() {
        // 返回学习页或切 Tab 时清除本局；代次变化使尚未返回的网络响应失效。
        // 根视图还会按登录会话重建，双重保证换账号不会复用旧题目或本地成绩。
        clearRound()
        booksGeneration = UUID()
        isLoading = false
        isLoadingBooks = false
        hasLoadedBooks = false
        books = []
        bookID = nil
        booksError = nil
    }

    private func clearRound() {
        roundGeneration = UUID()
        game = nil
        notice = nil
        errorMessage = nil
    }

    private func ensureCurrentSession() -> Bool {
        guard sessionContext.identifier == sessionIdentifier else {
            leave()
            return false
        }
        return true
    }
}

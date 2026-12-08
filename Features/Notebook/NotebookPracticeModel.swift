import Foundation
import Combine

/// 自由练习不持有 StudyService，也不调用正式评分接口。
/// 忘记、困难、良好只改变本轮顺序；轻松仅通过既有状态接口标记掌握，不提交评分或排期参数。
@MainActor
final class NotebookPracticeModel: ObservableObject {
    @Published private(set) var source: NotebookFilter
    @Published private(set) var queue: [NotebookWord] = []
    @Published private(set) var completedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var isFlipped = false
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var nextAfterId: String? = "0"
    @Published private(set) var isSaving = false
    @Published private(set) var masteryError: String?
    // 同一单词连续重练也更换卡片身份，让 SwiftUI 将它当作新一次展示。
    @Published private(set) var presentationID = UUID()
    // 空页和切换到 paused 首屏时也改变身份，让视图继续加载，而不是误停在空白卡片。
    @Published private(set) var pageID = UUID()

    private let service: NotebookService
    private var pagination: NotebookPagination
    private var generation = UUID()
    private var seenIDs: Set<String> = []

    init(source: NotebookFilter, service: NotebookService) {
        let source = source.supportsPractice ? source : .favorite
        self.source = source
        self.service = service
        pagination = NotebookPagination(filter: source)
    }

    var currentWord: NotebookWord? { queue.first }
    var canRate: Bool { currentWord != nil && isFlipped && !isLoading && !isSaving && masteryError == nil }
    var isComplete: Bool { hasLoaded && queue.isEmpty && nextAfterId == nil && !isLoading && !isSaving }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await loadMore()
    }

    func loadMore() async {
        guard !isLoading, !isSaving, masteryError == nil, let cursor = nextAfterId else { return }
        let current = generation
        isLoading = true
        errorMessage = nil
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await service.words(filter: pagination.queryFilter, afterId: cursor)
            try Task.checkCancellation()
            guard current == generation else { return }
            // 已完成的 ID 仍保留：收藏与暂停分页重叠时，不能把已练过的词再次加入本轮。
            let newWords = page.items.filter { source.contains($0) && seenIDs.insert($0.id).inserted }
            queue.append(contentsOf: newWords)
            totalCount = seenIDs.count
            pagination.accept(page, requestedCursor: cursor)
            nextAfterId = pagination.nextAfterId
            hasLoaded = true
            pageID = UUID()
        } catch is CancellationError {
        } catch {
            guard current == generation else { return }
            errorMessage = "练习词条加载失败：\(error.localizedDescription)"
        }
    }

    func restart(source: NotebookFilter) async {
        // 掌握写入期间不能切源或重开一轮，否则响应可能推进另一类的卡片。
        guard source.supportsPractice, !isSaving else { return }
        generation = UUID()
        self.source = source
        queue = []
        seenIDs = []
        pagination = NotebookPagination(filter: source)
        nextAfterId = "0"
        completedCount = 0
        totalCount = 0
        hasLoaded = false
        isLoading = false
        isFlipped = false
        masteryError = nil
        presentationID = UUID()
        await loadMore()
    }

    func flip() {
        guard currentWord != nil, !isSaving else { return }
        isFlipped.toggle()
    }

    func intervalText(for rating: StudyRating) -> String {
        switch rating {
        case .again: return "立即重练"
        case .hard:
            let gap = min(3, max(0, queue.count - 1))
            return gap == 0 ? "立即重练" : "\(gap) 张后重练"
        case .good: return "本轮不再重复"
        case .easy: return "移入已掌握"
        }
    }

    func rate(_ rating: StudyRating) async {
        guard canRate, let word = currentWord else { return }
        if rating == .easy {
            let current = generation
            isSaving = true
            defer { if current == generation { isSaving = false } }
            do {
                let result = try await service.updateStatus(word: word, status: .mastered)
                try Task.checkCancellation()
                guard current == generation else { return }
                guard result.wordId == word.id, result.status == .mastered else { throw APIError.invalidResponse }
                // 只有服务端确认后才移走卡片；不改 dueAt，也不伪造正式学习评分。
            } catch {
                guard current == generation else { return }
                // 409、断网和取消都可能使本地 version 过期。保留当前卡片及进度，要求重新读取整类，
                // 不自动重放 PUT，也不让用户用旧版本继续评分。若服务端其实已写入，刷新后会自然排除它。
                masteryError = "掌握状态未确认，请刷新本类闪卡后继续。"
                return
            }
        }
        queue.removeFirst()
        switch rating {
        case .again: queue.insert(word, at: 0)
        case .hard: queue.insert(word, at: min(3, queue.count))
        case .good, .easy: completedCount += 1
        }
        isFlipped = false
        presentationID = UUID()
    }

    func cancel() {
        // 退出页面后，迟到的写入或分页响应不能推进另一轮。
        generation = UUID()
        if isSaving { masteryError = "掌握状态未确认，请刷新本类闪卡后继续。" }
        isSaving = false
        isLoading = false
    }
}

extension NotebookWord {
    /// 只适配现有卡片展示需要的数据。保留真实 version/dueAt，绝不把适配值提交给正式学习。
    var studyCard: StudyCard {
        StudyCard(wordId: id, word: word, translation: translation,
                  version: version, dueAt: dueAt, state: state ?? "")
    }

    var studyWord: StudyWord {
        StudyWord(id: id, word: word, phonetic: phonetic, definition: definition,
                  translation: translation, pos: pos)
    }

    /// 真人发音继续使用词典的原始单词 ID；无需额外请求词条详情。
    var dictionaryWord: DictionaryWord {
        DictionaryWord(id: id, word: word, phonetic: phonetic, definition: definition,
                       translation: translation, pos: pos, collins: collins, oxford: oxford,
                       bnc: bnc, frq: frq, exchange: exchange, tags: tags, source: source)
    }
}

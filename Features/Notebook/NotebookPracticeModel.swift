import Foundation
import Combine

/// 自由练习只持有读分页的闭包，没有 StudyService，也没有任何写入学习进度的入口。
/// Again/Hard 只将当前词放回本轮队列，Good/Easy 只完成本轮的该词；退出后不保存这些选择。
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
    // 同一单词连续重练也更换卡片身份，让 SwiftUI 将它当作新一次展示。
    @Published private(set) var presentationID = UUID()

    private let fetchPage: (NotebookFilter, String) async throws -> NotebookPage
    private var generation = UUID()
    private var seenIDs: Set<String> = []
    private var seenCursors: Set<String> = []

    init(source: NotebookFilter, service: NotebookService) {
        self.source = source.supportsPractice ? source : .favorite
        fetchPage = { try await service.words(filter: $0, afterId: $1) }
    }

    var currentWord: NotebookWord? { queue.first }
    var canRate: Bool { currentWord != nil && isFlipped && !isLoading }
    var isComplete: Bool { hasLoaded && queue.isEmpty && nextAfterId == nil && !isLoading }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await loadMore()
    }

    func loadMore() async {
        guard !isLoading, let cursor = nextAfterId else { return }
        let current = generation
        isLoading = true
        errorMessage = nil
        defer { if current == generation { isLoading = false } }
        do {
            let page = try await fetchPage(source, cursor)
            try Task.checkCancellation()
            guard current == generation else { return }
            // 保留已经练过的 ID，重叠页不能把完成的词再次当成新词加入本轮。
            let newWords = page.items.filter { seenIDs.insert($0.id).inserted }
            queue.append(contentsOf: newWords)
            totalCount = seenIDs.count
            seenCursors.insert(cursor)
            nextAfterId = page.nextAfterId.flatMap { seenCursors.contains($0) ? nil : $0 }
            hasLoaded = true
        } catch is CancellationError {
        } catch {
            guard current == generation else { return }
            errorMessage = "练习词条加载失败：\(error.localizedDescription)"
        }
    }

    func restart(source: NotebookFilter) async {
        guard source.supportsPractice else { return }
        generation = UUID()
        self.source = source
        queue = []
        seenIDs = []
        seenCursors = []
        nextAfterId = "0"
        completedCount = 0
        totalCount = 0
        hasLoaded = false
        isLoading = false
        isFlipped = false
        presentationID = UUID()
        await loadMore()
    }

    func flip() {
        guard currentWord != nil else { return }
        isFlipped.toggle()
    }

    func intervalText(for rating: StudyRating) -> String {
        switch rating {
        case .again: return "立即重练"
        case .hard:
            let gap = min(3, max(0, queue.count - 1))
            return gap == 0 ? "立即重练" : "\(gap) 张后重练"
        case .good, .easy: return "本轮不再重复"
        }
    }

    func rate(_ rating: StudyRating) {
        guard canRate else { return }
        let word = queue.removeFirst()
        switch rating {
        case .again: queue.insert(word, at: 0)
        case .hard: queue.insert(word, at: min(3, queue.count))
        case .good, .easy: completedCount += 1
        }
        isFlipped = false
        presentationID = UUID()
    }

    func cancel() {
        // 即使网络底层暂时不能取消，离页前的响应也不能改写下一轮队列。
        generation = UUID()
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

import Foundation
import Combine

/// 分页、搜索各有请求代次；筛选或改词后，先前发出的响应即使迟到也不能覆盖新页面。
@MainActor
final class WordbookWordsModel: ObservableObject {
    @Published private(set) var words: [WordbookWord] = []
    @Published private(set) var nextAfterId: String?
    @Published private(set) var tag = ""
    @Published private(set) var tagError: String?
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var searchQuery = ""
    @Published private(set) var searchResults: [WordbookWord] = []
    @Published private(set) var isSearching = false
    @Published private(set) var hasSearched = false
    @Published private(set) var searchError: String?
    @Published private(set) var mutatingWordId: String?
    @Published private(set) var mutationError: String?
    @Published private(set) var notice: String?
    @Published private(set) var addedWordIds: Set<String> = []

    let book: Wordbook
    private let service: WordbookService
    private let membershipChanged: () async -> Void
    private var pageGeneration = UUID()
    private var searchGeneration = UUID()
    private var failedRefresh = false
    private var seenCursors: Set<String> = []

    init(book: Wordbook, service: WordbookService, membershipChanged: @escaping () async -> Void = {}) {
        self.book = book
        self.service = service
        self.membershipChanged = membershipChanged
    }

    var isMutating: Bool { mutatingWordId != nil }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await refresh()
    }

    func refresh() async {
        guard !isMutating else { return }
        pageGeneration = UUID()
        await fetch(afterId: nil, replacing: true)
    }

    func applyTag(_ value: String) async {
        guard !isMutating else { return }
        guard WordbookInput.validTag(value) else {
            // 表单错误不属于分页失败；保留当前页的加载更多能力，让用户修正输入即可。
            tagError = "标签只能填写一个原始标记，不能含空白，长度不能超过 255。"
            return
        }
        tagError = nil
        guard tag != value else { return }
        tag = value
        // 切换筛选立即清除旧行和游标，防止把旧标签下的单词误认为新筛选结果。
        words = []
        nextAfterId = nil
        hasLoaded = false
        await refresh()
    }

    func loadMore() async {
        guard hasLoaded, !isLoading, !isMutating, errorMessage == nil,
              let cursor = nextAfterId else { return }
        await fetch(afterId: cursor, replacing: false)
    }

    func retry() async {
        guard !isLoading, !isMutating else { return }
        if failedRefresh || !hasLoaded { await refresh() }
        else if let cursor = nextAfterId { await fetch(afterId: cursor, replacing: false) }
    }

    private func fetch(afterId: String?, replacing: Bool) async {
        let generation = pageGeneration
        isLoading = true
        errorMessage = nil
        defer { if generation == pageGeneration { isLoading = false } }
        do {
            let page = try await service.words(bookId: book.id, afterId: afterId, tag: tag)
            try Task.checkCancellation()
            guard generation == pageGeneration else { return }
            var seen = Set<String>()
            words = ((replacing ? [] : words) + page.items).filter { seen.insert($0.id).inserted }
            if replacing { seenCursors.removeAll() }
            if let afterId = afterId { seenCursors.insert(afterId) }
            // 不用页长判断结束；同时阻止重复或循环游标造成无限翻页。
            nextAfterId = page.nextAfterId.flatMap { seenCursors.contains($0) ? nil : $0 }
            hasLoaded = true
            failedRefresh = false
        } catch is CancellationError {
            // 页面取消不显示网络错误；后续可显式刷新或再次进入。
        } catch {
            guard generation == pageGeneration else { return }
            failedRefresh = replacing
            errorMessage = "单词加载失败：\(error.localizedDescription)"
        }
    }

    /// 输入每次变化即废弃旧结果，避免“新查询文字 + 旧查询结果”的误加词。
    func updateSearchQuery(_ value: String) {
        searchQuery = value
        searchGeneration = UUID()
        searchResults = []
        hasSearched = false
        isSearching = false
        searchError = nil
    }

    func search() async {
        guard let query = WordbookInput.name(searchQuery) else {
            searchError = "请输入要查找的单词，长度不能超过 255。"
            return
        }
        let generation = UUID()
        searchGeneration = generation
        isSearching = true
        searchError = nil
        defer { if generation == searchGeneration { isSearching = false } }
        do {
            let result = try await service.search(query: query)
            try Task.checkCancellation()
            guard generation == searchGeneration else { return }
            var seen = Set<String>()
            searchResults = result.filter { seen.insert($0.id).inserted }
            hasSearched = true
        } catch is CancellationError {
        } catch {
            guard generation == searchGeneration else { return }
            searchError = "查词失败：\(error.localizedDescription)"
        }
    }

    func isKnownMember(_ id: String) -> Bool {
        addedWordIds.contains(id) || words.contains(where: { $0.id == id })
    }

    func add(_ word: WordbookWord) async {
        // 首屏或标签页读取时暂缓成员修改；否则失败的 PUT 可能废弃唯一在途首屏而无法恢复。
        guard book.showsMembershipControls, !isMutating, !isLoading, !isKnownMember(word.id) else { return }
        beginMutation(word.id)
        defer { mutatingWordId = nil }
        do {
            try await service.add(bookId: book.id, wordId: word.id)
            addedWordIds.insert(word.id)
            notice = "已加入「\(book.name)」。"
            // PUT 幂等且不返回是否新插入，不能自行把词数加一。重新读取权威词数和首屏。
            // 也不能把搜索结果直接塞到带标签的分页中，它可能不匹配当前标签或 ID 顺序。
            await fetch(afterId: nil, replacing: true)
            await membershipChanged()
        } catch {
            mutationError = "加词失败：\(error.localizedDescription)"
        }
    }

    func remove(_ word: WordbookWord) async {
        guard book.showsMembershipControls, !isMutating, !isLoading else { return }
        beginMutation(word.id)
        defer { mutatingWordId = nil }
        do {
            try await service.remove(bookId: book.id, wordId: word.id)
            // 收到 204 才移除行；失败时原行仍可见，不会丢失位置或误报操作成功。
            words.removeAll { $0.id == word.id }
            addedWordIds.remove(word.id)
            notice = WordbookInput.removalMessage
            await membershipChanged()
        } catch {
            mutationError = "移词失败：\(error.localizedDescription)"
        }
    }

    private func beginMutation(_ wordId: String) {
        mutatingWordId = wordId
        mutationError = nil
        notice = nil
        // 已在途的旧页可能仍包含刚删除的成员。废弃其代次，防止移除后单词重新出现。
        pageGeneration = UUID()
        isLoading = false
    }
}

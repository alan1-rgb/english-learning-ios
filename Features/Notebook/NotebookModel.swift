import Foundation
import Combine

/// 一个模型对应一个笔记本页面。请求代次用于丢弃切换筛选前发出的旧响应。
@MainActor
final class NotebookModel: ObservableObject {
    @Published private(set) var filter: NotebookFilter = .favorite
    @Published private(set) var words: [NotebookWord] = []
    @Published private(set) var counts: NotebookCounts?
    @Published private(set) var nextAfterId: String?
    // 自动续页使用成功响应签发的凭据；旧列表底部即使晚触发，也不能读取新筛选的下一页。
    @Published private(set) var automaticPage: AutomaticPage?

    struct AutomaticPage: Hashable {
        let generation: UUID
        let source: NotebookQueryFilter
        let cursor: String
    }
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingCounts = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var countsError: String?
    @Published private(set) var mutationError: String?
    @Published private(set) var notice: String?
    @Published private(set) var mutatingWordId: String?
    @Published private(set) var requiresRefresh = false
    /// 处于 5 秒 Undo 撤销窗口内的待移出单词 ID：列表先乐观隐藏，撤销即原位恢复，到期才提交网络请求。
    @Published private(set) var pendingRemovalIDs: Set<String> = []

    /// 供生词本列表渲染的可见词条（自动排除处于 5 秒撤销窗口中的词条）。
    var visibleWords: [NotebookWord] {
        guard !pendingRemovalIDs.isEmpty else { return words }
        return words.filter { !pendingRemovalIDs.contains($0.id) }
    }

    private let service: NotebookService
    private var generation = UUID()
    private var countsGeneration = UUID()
    // 列表与整类练习共用同一个分页状态机，防止暂停词只在其中一个入口出现。
    private var pagination = NotebookPagination(filter: .favorite)
    @Published var selectedWord: NotebookWord?
    private var failedRefresh = false

    init(service: NotebookService) { self.service = service }

    var isMutating: Bool { mutatingWordId != nil }
    var canMutate: Bool { hasLoaded && !isLoading && !isMutating && !requiresRefresh }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await refresh()
    }

    func select(_ filter: NotebookFilter) async {
        guard !isMutating, self.filter != filter else { return }
        self.filter = filter
        words = []
        nextAfterId = nil
        hasLoaded = false
        mutationError = nil
        notice = nil
        await refresh()
    }

    func refresh() async {
        guard !isMutating else { return }
        generation = UUID()
        // 刷新期间撤销底部旧凭据，等首屏成功后再允许自动续页。
        automaticPage = nil
        let current = generation
        await fetch(afterId: "0", replacing: true)
        guard current == generation else { return }
        await refreshCounts()
    }

    func refreshCounts() async {
        let current = UUID()
        countsGeneration = current
        isLoadingCounts = true
        countsError = nil
        defer { if current == countsGeneration { isLoadingCounts = false } }
        do {
            let result = try await service.counts()
            try Task.checkCancellation()
            guard current == countsGeneration else { return }
            counts = result
        } catch is CancellationError {
        } catch {
            guard current == countsGeneration else { return }
            // 计数失败不能把徽标伪装成 0，也不能阻止已加载列表继续使用。
            counts = nil
            countsError = "计数加载失败：\(error.localizedDescription)"
        }
    }

    func loadMore() async {
        guard hasLoaded, !isLoading, !isMutating, !requiresRefresh,
              errorMessage == nil, let cursor = nextAfterId else { return }
        await fetch(afterId: cursor, replacing: false)
    }

    /// 底部占位行每次出现时只消费自己的凭据，网络失败后必须由用户点“重试加载”。
    /// source 也属于身份：favorite 的 "0" 与 paused 的 "0" 是两次不同的分页。
    func loadAutomatically(_ page: AutomaticPage) async {
        guard page == automaticPage, page.generation == generation else { return }
        await loadMore()
    }

    func retry() async {
        guard !isLoading, !isMutating else { return }
        if failedRefresh || !hasLoaded || requiresRefresh {
            await refresh()
        } else if let cursor = nextAfterId {
            await fetch(afterId: cursor, replacing: false)
        }
    }

    private func fetch(afterId: String, replacing: Bool) async {
        let current = generation
        let requestedFilter = filter
        isLoading = true
        errorMessage = nil
        defer { if current == generation { isLoading = false } }
        do {
            var paging = replacing ? NotebookPagination(filter: requestedFilter) : pagination
            let page = try await service.words(filter: paging.queryFilter, afterId: afterId)
            try Task.checkCancellation()
            guard current == generation else { return }
            var ids = Set<String>()
            // 服务端标记可能与状态重叠，必须先执行页面映射，再按 ID 合并两条数据流。
            words = ((replacing ? [] : words) + page.items)
                .filter { requestedFilter.contains($0) && ids.insert($0.id).inserted }
            paging.accept(page, requestedCursor: afterId)
            pagination = paging
            nextAfterId = paging.nextAfterId
            // 空页也签发新凭据，底部仍可继续；循环游标已由 NotebookPagination 截断。
            automaticPage = paging.nextAfterId.map {
                AutomaticPage(generation: current, source: paging.queryFilter, cursor: $0)
            }
            if let selected = selectedWord {
                // 首屏刷新后没有权威行时收起详情，避免第二页旧快照携带过期版本继续写入。
                selectedWord = words.first { $0.id == selected.id }
            }
            hasLoaded = true
            failedRefresh = false
            if replacing { requiresRefresh = false }
        } catch is CancellationError {
        } catch {
            guard current == generation else { return }
            // 撤销触底凭据，避免 SwiftUI 重建行时连续重试同一个失败请求。
            automaticPage = nil
            failedRefresh = replacing
            errorMessage = "单词加载失败：\(error.localizedDescription)"
        }
    }

    /// 乐观暂藏一条待移出生词本的单词（进入 5 秒 Undo 撤销窗口）：
    /// 若当前详情页正好打开着这条会被移出分类的单词，一并安全关闭详情避免携带旧状态继续修改。
    @discardableResult
    func stageRemoval(wordID: String) -> NotebookWord? {
        guard canMutate,
              !pendingRemovalIDs.contains(wordID),
              let currentWord = words.first(where: { $0.id == wordID }) else {
            return nil
        }
        pendingRemovalIDs.insert(wordID)
        if selectedWord?.id == wordID {
            selectedWord = nil
        }
        return currentWord
    }

    /// 撤销 5 秒窗口内的待移出单词，使其立刻原位恢复可见。
    func undoStagedRemoval(wordID: String) {
        pendingRemovalIDs.remove(wordID)
    }

    /// 5 秒撤销窗口到期（或划走/退后台/顶替）后提交真实移除请求：
    /// 若服务端失败，解除暂藏并复用 `perform` 的刷新回滚机制，返回 `false` 供视图弹出 3s 错误提示。
    @discardableResult
    func commitStagedRemoval(action: NotebookAction, word: NotebookWord) async -> Bool {
        guard pendingRemovalIDs.contains(word.id) else { return true }
        pendingRemovalIDs.remove(word.id)
        await perform(action, word: word)
        return mutationError == nil
    }

    func perform(_ action: NotebookAction, word: NotebookWord) async {
        // 按 ID 从当前行取 version，不使用菜单打开时捕获的旧副本。
        guard canMutate, let currentWord = words.first(where: { $0.id == word.id }),
              action.isAvailable(for: currentWord) else { return }
        mutatingWordId = word.id
        mutationError = nil
        notice = nil
        generation = UUID()
        // 使修改前的计数请求失效，防止慢响应覆盖修改后的权威计数。
        countsGeneration = UUID()
        isLoadingCounts = false
        defer { mutatingWordId = nil }
        do {
            if let status = action.status {
                let result = try await service.updateStatus(word: currentWord, status: status)
                guard result.wordId == word.id, result.status == status else {
                    throw APIError.invalidResponse
                }
                if let index = words.firstIndex(where: { $0.id == word.id }) {
                    words[index].status = result.status
                    words[index].version = result.version
                }
            } else {
                try await service.updateFlag(wordId: word.id, action: action)
                if let index = words.firstIndex(where: { $0.id == word.id }) {
                    words[index].favorite = action == .favorite
                }
            }
            // 仅在服务器确认后移除不再匹配的行；失败时原行保持可见。
            words.removeAll { !filter.contains($0) }
            // 详情使用确认后的同一份词条；移出当前分类时关闭详情，避免拿旧 version 继续修改。
            if selectedWord?.id == word.id { selectedWord = words.first { $0.id == word.id } }
            notice = "已\(action.title)。"
            requiresRefresh = true
            await fetch(afterId: "0", replacing: true)
            await refreshCounts()
        } catch is CancellationError {
            // 取消可能发生在服务端已经写入之后；刷新前禁止再带旧 version 修改。
            requiresRefresh = true
            mutationError = "操作已中断，请刷新确认最新状态。"
        } catch {
            // 409 必须刷新；其他写入失败也重新读取，涵盖响应丢失但服务端已成功的情况。
            let conflict: Bool
            if case APIError.http(statusCode: 409, code: _, message: _) = error { conflict = true }
            else { conflict = false }
            mutationError = conflict ? "单词状态已在其他位置更新，已请求刷新，请核对后重试。"
                : "操作未确认：\(error.localizedDescription)"
            requiresRefresh = true
            await fetch(afterId: "0", replacing: true)
            await refreshCounts()
        }
    }

}

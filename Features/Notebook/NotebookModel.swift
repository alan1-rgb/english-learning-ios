import Foundation
import Combine

/// 一个模型对应一个笔记本页面。请求代次用于丢弃切换筛选前发出的旧响应。
@MainActor
final class NotebookModel: ObservableObject {
    @Published private(set) var filter: NotebookFilter = .favorite
    @Published private(set) var words: [NotebookWord] = []
    @Published private(set) var counts: NotebookCounts?
    @Published private(set) var nextAfterId: String?
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingCounts = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var countsError: String?
    @Published private(set) var mutationError: String?
    @Published private(set) var notice: String?
    @Published private(set) var mutatingWordId: String?
    @Published private(set) var requiresRefresh = false

    private let service: NotebookService
    private var generation = UUID()
    private var countsGeneration = UUID()
    private var seenCursors: Set<String> = []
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
            let page = try await service.words(filter: requestedFilter, afterId: afterId)
            try Task.checkCancellation()
            guard current == generation else { return }
            var ids = Set<String>()
            words = ((replacing ? [] : words) + page.items).filter { ids.insert($0.id).inserted }
            if replacing { seenCursors = [] }
            seenCursors.insert(afterId)
            // 服务器游标原样回传，且防止异常的重复/循环游标导致无限请求。
            nextAfterId = page.nextAfterId.flatMap { seenCursors.contains($0) ? nil : $0 }
            hasLoaded = true
            failedRefresh = false
            if replacing { requiresRefresh = false }
        } catch is CancellationError {
        } catch {
            guard current == generation else { return }
            failedRefresh = replacing
            errorMessage = "单词加载失败：\(error.localizedDescription)"
        }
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
                    if action == .unfavorite { words[index].favorite = false }
                    if action == .clearMistaken { words[index].mistaken = false }
                }
            }
            // 仅在服务器确认后移除不再匹配的行；失败时原行保持可见。
            words.removeAll { !matchesFilter($0) }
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

    private func matchesFilter(_ word: NotebookWord) -> Bool {
        switch filter {
        case .favorite: return word.favorite
        case .mistaken: return word.mistaken
        case .paused: return word.status == .paused
        case .mastered: return word.status == .mastered
        }
    }
}

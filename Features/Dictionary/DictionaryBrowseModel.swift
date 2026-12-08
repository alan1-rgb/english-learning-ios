import Combine
import Foundation

/// 一个页面固定一个标签，每次点选创建独立模型，避免不同标签的词条和游标互相混用。
/// fetch 可注入测试响应；正式页面始终使用绑定当前登录会话的 DictionaryService。
@MainActor
final class DictionaryBrowseModel: ObservableObject {
    let tag: String?
    @Published private(set) var words: [DictionaryWord] = []
    @Published private(set) var nextAfterId: String?
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private let fetch: (String?, String) async throws -> DictionaryBrowsePage
    private var generation = UUID()
    private var seenCursors: Set<String> = []
    private var failedRefresh = false

    init(tag: String?, fetch: @escaping (String?, String) async throws -> DictionaryBrowsePage) {
        self.tag = tag
        self.fetch = fetch
    }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await refresh()
    }

    func refresh() async {
        // 刷新可以取代在途的下一页；旧响应不能再追加到新首屏，也不能关闭新请求的加载提示。
        generation = UUID()
        await load(afterId: "0", replacing: true)
    }

    func loadMore() async {
        guard hasLoaded, !isLoading, errorMessage == nil, let cursor = nextAfterId else { return }
        await load(afterId: cursor, replacing: false)
    }

    func retry() async {
        guard !isLoading else { return }
        if failedRefresh || !hasLoaded { await refresh() }
        else if let cursor = nextAfterId { await load(afterId: cursor, replacing: false) }
    }

    private func load(afterId: String, replacing: Bool) async {
        let request = generation
        isLoading = true
        errorMessage = nil
        defer { if generation == request { isLoading = false } }
        do {
            let page = try await fetch(tag, afterId)
            try Task.checkCancellation()
            guard generation == request else { return }
            // 共享词库导入期间可能出现重叠页。按 ID 去重并保留服务端顺序，避免 SwiftUI 行身份冲突。
            var ids = Set<String>()
            words = ((replacing ? [] : words) + page.items).filter { ids.insert($0.id).inserted }
            if replacing { seenCursors.removeAll() }
            seenCursors.insert(afterId)
            // 空页和短页也可能有下一页；仅按游标继续，同时拦住重复或循环游标造成的无限翻页。
            nextAfterId = page.nextAfterId.flatMap { seenCursors.contains($0) ? nil : $0 }
            hasLoaded = true
            failedRefresh = false
        } catch {
            guard generation == request, !(error is CancellationError), !Task.isCancelled else { return }
            // 失败不清空已有词条，也不推进游标。刷新失败重试首屏，翻页失败重试同一游标。
            failedRefresh = replacing
            errorMessage = "词条加载失败：\(error.localizedDescription)"
        }
    }

    func cancel() {
        generation = UUID()
        isLoading = false
    }
}

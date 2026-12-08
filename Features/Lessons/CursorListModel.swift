import Foundation
import Combine

/// 两级列表共用游标规则：afterId 是服务器给出的不透明值，不能用最后一行 ID 自行推算。
struct ContentPage<Item: Decodable>: Decodable {
    let items: [Item]
    let nextAfterId: String?
}

@MainActor
final class CursorListModel<Item: Decodable & Identifiable>: ObservableObject {
    @Published private(set) var items: [Item] = []
    @Published private(set) var nextAfterId: String?
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorMessage: String?

    private let fetch: (String?) async throws -> ContentPage<Item>
    private let failureMessage: String
    // 刷新可以抢占旧的追加请求。代次只允许最新请求落地，旧页即使晚到也不会混入新列表。
    private var generation = UUID()
    private var failedRefresh = false
    // 搜索会连续读取后续页；记住本轮已消费的游标，拦截 A → B → A 这类循环响应。
    private var consumedCursors = Set<String>()

    init(failureMessage: String, fetch: @escaping (String?) async throws -> ContentPage<Item>) {
        self.failureMessage = failureMessage
        self.fetch = fetch
    }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await refresh()
    }

    func refresh() async {
        generation = UUID()
        await load(afterId: nil, replacing: true)
    }

    func loadMore() async {
        guard hasLoaded, !isLoading, errorMessage == nil, let cursor = nextAfterId else { return }
        await load(afterId: cursor, replacing: false)
    }

    /// 搜索覆盖整个目录；任一页失败立即停止，已有结果保留，用户重试后可继续。
    func loadRemainingPages(untilCount: Int? = nil) async {
        let requestGeneration = generation
        // 首页只需前三门课程；与全目录搜索共用同一个停止规则，取消或游标不前进都不会空转。
        while generation == requestGeneration, hasLoaded, !isLoading,
              untilCount.map({ items.count < $0 }) ?? true,
              errorMessage == nil, let cursor = nextAfterId, !Task.isCancelled {
            await loadMore()
            // 服务主动抛出 CancellationError 时任务本身未必已取消；游标不前进就结束本轮。
            if nextAfterId == cursor { break }
        }
    }

    func retry() async {
        guard !isLoading else { return }
        if failedRefresh || !hasLoaded {
            await refresh()
        } else if let cursor = nextAfterId {
            await load(afterId: cursor, replacing: false)
        }
    }

    private func load(afterId: String?, replacing: Bool) async {
        let requestGeneration = generation
        isLoading = true
        errorMessage = nil
        defer {
            if generation == requestGeneration { isLoading = false }
        }
        do {
            let page = try await fetch(afterId)
            try Task.checkCancellation()
            guard generation == requestGeneration else { return }
            // 重叠页按 ID 去重；刷新成功后才替换旧数据，所以离线刷新仍能保留可浏览内容。
            var seen = Set<Item.ID>()
            items = ((replacing ? [] : items) + page.items).filter { seen.insert($0.id).inserted }
            if replacing { consumedCursors.removeAll() }
            if let afterId = afterId { consumedCursors.insert(afterId) }
            // 服务器若返回任何已消费游标便停止，避免搜索或列表底部无限请求同一组页。
            nextAfterId = page.nextAfterId.flatMap { consumedCursors.contains($0) ? nil : $0 }
            hasLoaded = true
            failedRefresh = false
        } catch is CancellationError {
            // 视图离开导致取消不算加载失败，下次显示时仍可重试。
        } catch {
            guard generation == requestGeneration else { return }
            failedRefresh = replacing
            errorMessage = failureMessage
        }
    }
}

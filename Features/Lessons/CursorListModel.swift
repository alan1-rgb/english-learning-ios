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
            // 服务器若错误地返回原游标，停止自动加载，避免列表底部无限请求同一页。
            nextAfterId = page.nextAfterId == afterId ? nil : page.nextAfterId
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

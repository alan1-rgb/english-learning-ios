import Combine
import Foundation

/// 标签目录独立加载；失败与“共享词库尚无标签”分开显示，避免网络错误伪装成空目录。
@MainActor
final class DictionaryTagsModel: ObservableObject {
    @Published private(set) var tags: [DictionaryTag] = []
    @Published private(set) var message: String?
    @Published private(set) var hasLoaded = false
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private let fetch: () async throws -> DictionaryTagsResponse
    private var generation = UUID()

    init(fetch: @escaping () async throws -> DictionaryTagsResponse) {
        self.fetch = fetch
    }

    var explanation: String {
        // 仅用去空白检查判断是否有内容；展示时仍返回完整原文，不改写后端说明。
        if let message = message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return message
        }
        return "标签来自词条的原始标记，词数为已导入的共享词条数。"
    }

    func loadIfNeeded() async {
        guard !hasLoaded, !isLoading else { return }
        await refresh()
    }

    func refresh() async {
        let request = UUID()
        generation = request
        isLoading = true
        errorMessage = nil
        defer { if generation == request { isLoading = false } }
        do {
            let response = try await fetch()
            try Task.checkCancellation()
            guard generation == request else { return }
            tags = response.items
            message = response.message
            hasLoaded = true
        } catch {
            guard generation == request, !(error is CancellationError), !Task.isCancelled else { return }
            errorMessage = "标签加载失败：\(error.localizedDescription)"
        }
    }

    func cancel() {
        // 页面离开后，即使网络层迟到返回，也不再更新这次展示；再次进入可重新加载。
        generation = UUID()
        isLoading = false
    }
}

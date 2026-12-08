import Combine
import Foundation

/// 收藏列表返回平铺的完整词条，额外的学习状态字段不影响词典展示组件复用。
struct WordbookFavoritesPage: Decodable {
    let items: [DictionaryWord]
    let nextAfterId: String?
}

/// 收藏与词书分开读取，避免把收藏误当作某本自建词书的成员；旧分页结果不能覆盖新刷新。
@MainActor
final class WordbookFavoritesModel: ObservableObject {
    @Published private(set) var words: [DictionaryWord] = []
    @Published private(set) var nextAfterId: String?
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorMessage: String?
    private let service: WordbookService
    private var generation = UUID()
    private var failedCursor: String?

    init(service: WordbookService) { self.service = service }

    func refresh() async { await load(cursor: nil, replacing: true) }

    func retry() async {
        guard !isLoading else { return }
        // 刷新失败和分页失败不能混用：按刚才失败的游标重试，nil 表示重新读取首页。
        await load(cursor: failedCursor, replacing: failedCursor == nil)
    }

    func loadNext() async {
        guard !isLoading, let cursor = nextAfterId else { return }
        await load(cursor: cursor, replacing: false)
    }

    private func load(cursor: String?, replacing: Bool) async {
        let request = UUID()
        generation = request
        isLoading = true
        errorMessage = nil
        defer { if generation == request { isLoading = false } }
        do {
            let page = try await service.favorites(afterId: cursor)
            try Task.checkCancellation()
            guard generation == request else { return }
            // 游标由服务端提供，不能用展示顺序猜测；重复游标会造成无限“加载更多”，应报告失败。
            if let next = page.nextAfterId, next == cursor { throw APIError.invalidResponse }
            var seen = Set<String>()
            words = (replacing ? page.items : words + page.items).filter { seen.insert($0.id).inserted }
            nextAfterId = page.nextAfterId
            hasLoaded = true
        } catch is CancellationError {
        } catch {
            guard generation == request else { return }
            // 失败保留已展示内容和原游标，重试继续同一页，不跳过尚未取得的收藏。
            failedCursor = cursor
            errorMessage = "生词收藏读取失败：\(error.localizedDescription)"
        }
    }
}

import Foundation
import Combine

/// 列表写操作串行执行：读取期间不改选书，保存期间不刷新，避免旧 GET 覆盖刚提交的状态。
@MainActor
final class WordbookListModel: ObservableObject {
    @Published private(set) var books: [Wordbook] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isCreating = false
    @Published private(set) var savingBookId: String?
    @Published private(set) var hasLoaded = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var notice: String?
    let service: WordbookService
    // 详情页可能在父列表仍读取时修改成员。记下刷新需求，不能因忙碌直接吞掉词数更新。
    private var needsRefresh = false

    init(service: WordbookService) { self.service = service }

    var isBusy: Bool { isLoading || isCreating || savingBookId != nil }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await refresh()
    }

    func refresh() async {
        needsRefresh = true
        guard !isBusy else { return }
        // 多次忙碌刷新合并为一次后续读取；即使旧 GET 最后才到，也会接着取修改后的词数。
        var isQueuedRead = false
        repeat {
            needsRefresh = false
            await fetchBooks()
            if Task.isCancelled {
                // 后续 GET 一旦开始就已清除 needsRefresh，但它在取消时仍未完成刷新职责。
                // 将这份需求放回队列，再交给未取消的新任务，避免第二次读取途中离页丢失更新。
                if isQueuedRead { needsRefresh = true }
                resumePendingRefresh()
                return
            }
            isQueuedRead = true
        } while needsRefresh
    }

    private func resumePendingRefresh() {
        guard needsRefresh else { return }
        // defer 不能 await，因此让独立任务在创建或保存释放忙碌状态之后继续读取。
        Task { await refresh() }
    }

    private func fetchBooks() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let result = try await service.books()
            try Task.checkCancellation()
            books = result
            hasLoaded = true
        } catch is CancellationError {
            // 取消不清空旧列表，重新进入页面还可以再次读取。
        } catch {
            errorMessage = "词书加载失败：\(error.localizedDescription)"
        }
    }

    /// 返回 true 表示 POST 已成功；即使后续 GET 失败也应关闭创建表单，避免用户误建第二本。
    func create(name: String) async -> Bool {
        guard !isBusy else { return false }
        guard let name = WordbookInput.name(name) else {
            errorMessage = "请填写词书名称；名称过长时请适当缩短。"
            return false
        }
        isCreating = true
        errorMessage = nil
        notice = nil
        defer {
            isCreating = false
            resumePendingRefresh()
        }
        do {
            let created = try await service.create(name: name)
            // 201 的 BookView 已是权威响应；先保留它，随后列表读取失败也不会让创建结果消失。
            if !books.contains(where: { $0.id == created.id }) { books.append(created) }
            notice = "已创建「\(created.name)」。"
            await fetchBooks()
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = "创建词书失败：\(error.localizedDescription)"
            return false
        }
    }

    func select(bookId: String, enabled: Bool, priority: Int) async {
        guard !isBusy, let index = books.firstIndex(where: { $0.id == bookId }) else { return }
        guard (0...1000).contains(priority) else {
            errorMessage = "新词优先级必须在 0–1000 之间。"
            return
        }
        let previous = books[index]
        errorMessage = nil
        notice = nil
        guard previous.enabled != enabled || previous.newWordPriority != priority else { return }
        savingBookId = bookId
        // 乐观更新让开关立即响应；保存时禁止继续编辑，失败后可完整恢复这两个相关字段。
        books[index].enabled = enabled
        books[index].newWordPriority = priority
        defer {
            savingBookId = nil
            resumePendingRefresh()
        }
        do {
            try await service.select(bookId: bookId, enabled: enabled, priority: priority)
        } catch {
            if let currentIndex = books.firstIndex(where: { $0.id == bookId }) {
                books[currentIndex] = previous
            }
            errorMessage = "选书设置未保存，已恢复原值：\(error.localizedDescription)"
        }
    }
}

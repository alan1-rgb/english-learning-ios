import Combine
import Foundation

/// 来源在点词时固定，不能随着课文播放切到下一句；后端会同时保存生词收藏与句子关联。
/// 遵循 Hashable 以便作为值类型导航路由 `LessonReaderDestination.wordDetail` 的参数直接入栈。
struct DictionaryLessonSource: Hashable {
    let lessonId: String
    let contentVersion: Int
    let sentenceIndex: Int
}

/// 收藏成功只以服务器回执为准；失败仍保留原来源和重试按钮，不提前显示“已收藏”。
@MainActor
final class DictionaryCollectionModel: ObservableObject {
    @Published private(set) var isSaving = false
    @Published private(set) var isLoadingBooks = false
    @Published private(set) var hasLoadedBooks = false
    @Published private(set) var books: [Wordbook] = []
    @Published private(set) var collected = false
    @Published private(set) var addedBookIDs: Set<String> = []
    @Published private(set) var errorMessage: String?
    @Published private(set) var booksError: String?
    @Published private(set) var notice: String?
    let source: DictionaryLessonSource?
    private let wordID: String
    private let dictionary: DictionaryService
    private let wordbooks: WordbookService

    init(wordID: String, service: DictionaryService, source: DictionaryLessonSource?) {
        self.wordID = wordID
        self.source = source
        dictionary = service
        wordbooks = WordbookService(client: service.client)
    }

    func collect() async {
        guard let source = source, !isSaving, !collected else { return }
        isSaving = true
        errorMessage = nil
        notice = nil
        defer { isSaving = false }
        do {
            try await dictionary.collect(wordID: wordID, source: source)
            collected = true
            notice = "已收藏到生词本，并保留课文来源。"
        } catch is CancellationError {
            // 换账号会让旧服务取消；旧页面不显示成功，也不把旧收藏提交给下一账号。
        } catch {
            errorMessage = "收藏失败：\(error.localizedDescription)"
        }
    }

    func loadBooks() async {
        guard !isLoadingBooks else { return }
        isLoadingBooks = true
        booksError = nil
        defer { isLoadingBooks = false }
        do {
            let values = try await wordbooks.books()
            try Task.checkCancellation()
            // 沿用词书模块已有可编辑规则；公共词书不能通过此入口修改成员。
            books = values.filter(\.showsMembershipControls)
            hasLoadedBooks = true
        } catch is CancellationError {
        } catch {
            booksError = "读取词书失败：\(error.localizedDescription)"
        }
    }

    func add(to book: Wordbook) async {
        guard book.showsMembershipControls, books.contains(where: { $0.id == book.id }),
              !isSaving, !addedBookIDs.contains(book.id) else { return }
        isSaving = true
        errorMessage = nil
        notice = nil
        defer { isSaving = false }
        do {
            try await wordbooks.add(bookId: book.id, wordId: wordID)
            addedBookIDs.insert(book.id)
            notice = "已加入「\(book.name)」。"
        } catch is CancellationError {
        } catch {
            errorMessage = "加入词书失败：\(error.localizedDescription)"
        }
    }
}

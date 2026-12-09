import Combine
import Foundation

/// 卡片只接收查询文字与固定的课文来源，不依赖选词手柄或 UITextView 的范围类型。
/// translation 是所在句子的已有翻译；它不能冒充单词或词组的翻译。
struct LessonLookupCardInput: Hashable {
    let query: String
    let isSentence: Bool
    let translation: String?
    let source: DictionaryLessonSource

    init(query: String, isSentence: Bool, translation: String? = nil, source: DictionaryLessonSource) {
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isSentence = isSentence
        self.translation = translation
        self.source = source
    }

    // SwiftUI 的 task(id:) 需要 Hashable。来源 DTO 目前只有 Equatable，
    // 在输入中逐字段计算哈希即可，不必为了 UI 任务身份修改共享词典类型。
    func hash(into hasher: inout Hasher) {
        hasher.combine(query)
        hasher.combine(isSentence)
        hasher.combine(translation)
        hasher.combine(source.lessonId)
        hasher.combine(source.contentVersion)
        hasher.combine(source.sentenceIndex)
    }

    var kind: LessonLookupQueryKind {
        if isSentence { return .sentence }
        return query.contains(where: { $0.isWhitespace }) ? .phrase : .word
    }
}

/// 整句由调用方明确指定；连字符词和缩写不因为包含标点就被拆成多个词。
enum LessonLookupQueryKind: Equatable { case word, phrase, sentence }

enum LessonLookupCardTab: String, CaseIterable, Identifiable {
    case entry, phonetic, definition, translation
    var id: String { rawValue }
    var title: String {
        switch self {
        case .entry: return "词条"
        case .phonetic: return "音标"
        case .definition: return "释义"
        case .translation: return "翻译"
        }
    }
}

/// 书签只有一个真值：NotebookWord.favorite。自动加入生词本与手动收藏不会维护两套布尔值。
/// 网络操作通过闭包注入，测试可故意延迟旧响应，验证它不能覆盖新选词或继续收藏旧词。
@MainActor
final class LessonLookupCardModel: ObservableObject {
    typealias Search = (String) async throws -> [DictionaryWord]
    typealias Collect = (String, DictionaryLessonSource) async throws -> Void
    typealias ReadNotebook = (String) async throws -> NotebookWord?
    typealias UpdateFlag = (String, NotebookAction) async throws -> Void
    typealias UpdateStatus = (NotebookWord, NotebookStatus) async throws -> NotebookStatusResponse

    @Published private(set) var input: LessonLookupCardInput?
    @Published private(set) var word: DictionaryWord?
    @Published private(set) var notebookWord: NotebookWord?
    @Published private(set) var isLoading = false
    @Published private(set) var isUpdatingNotebook = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var notebookError: String?
    @Published private(set) var requiresRefresh = false
    @Published var selectedTab: LessonLookupCardTab = .entry

    private let search: Search
    private let collect: Collect
    private let readNotebook: ReadNotebook
    private let updateFlag: UpdateFlag
    private let updateStatus: UpdateStatus
    private var generation = UUID()
    // 成功收录过的来源只记回执，不作为书签状态。重试查询不能撤销用户刚刚取消收藏的决定。
    private var collectionReceipts: Set<String> = []

    init(search: @escaping Search, collect: @escaping Collect,
         readNotebook: @escaping ReadNotebook, updateFlag: @escaping UpdateFlag,
         updateStatus: @escaping UpdateStatus) {
        self.search = search
        self.collect = collect
        self.readNotebook = readNotebook
        self.updateFlag = updateFlag
        self.updateStatus = updateStatus
    }

    convenience init(service: DictionaryService) {
        let notebook = NotebookService(client: service.client)
        self.init(search: service.search, collect: service.collect,
                  readNotebook: { id in try await Self.readWord(id: id, service: notebook) },
                  updateFlag: notebook.updateFlag, updateStatus: notebook.updateStatus)
    }

    var isFavorite: Bool? { notebookWord?.favorite }
    var isMastered: Bool { notebookWord?.status == .mastered }
    var canMutate: Bool {
        word != nil && notebookWord != nil && !isLoading && !isUpdatingNotebook && !requiresRefresh
    }
    var translation: String? {
        input?.kind == .sentence ? DictionaryText.readable(input?.translation)
            : DictionaryText.readable(word?.translation)
    }

    func load(_ input: LessonLookupCardInput) async {
        generation = UUID()
        let request = generation
        let changed = self.input != input
        self.input = input
        word = nil
        notebookWord = nil
        errorMessage = nil
        notebookError = nil
        requiresRefresh = false
        isUpdatingNotebook = false
        if changed { selectedTab = input.kind == .sentence ? .translation : .entry }
        isLoading = true
        defer { if generation == request { isLoading = false } }

        // 整句只展示课文本身的翻译，不能将整句写入词典、生词本或自动请求详解。
        guard !input.query.isEmpty else { isLoading = false; return }
        guard input.kind != .sentence else { isLoading = false; return }
        do {
            let results = try await search(input.query)
            try validate(request)
            // 单词接受服务端还原后的词头；词组只接受整串相同的词条，不能偷偷拆词或还原。
            let match = input.kind == .phrase
                ? results.first { Self.exactKey($0.word) == Self.exactKey(input.query) }
                : results.first
            guard let match = match else { return }
            word = match
            await synchronizeNotebook(word: match, input: input, request: request)
        } catch is CancellationError {
            // SwiftUI 的 task 取消与主动 close 都不显示错误，迟到结果由代次校验拦截。
        } catch {
            guard generation == request else { return }
            errorMessage = "查词失败：\(error.localizedDescription)"
        }
    }

    /// 只在尚未收到自动收藏回执时重试 PUT；状态加载失败则仅重新读取 Notebook。
    func retryNotebook() async {
        guard let word = word, let input = input, !isLoading, !isUpdatingNotebook else { return }
        await synchronizeNotebook(word: word, input: input, request: generation)
    }

    private func synchronizeNotebook(word: DictionaryWord, input: LessonLookupCardInput, request: UUID) async {
        isUpdatingNotebook = true
        notebookError = nil
        defer { if generation == request { isUpdatingNotebook = false } }
        do {
            try validate(request)
            let receipt = "\(input.source.lessonId):\(input.source.contentVersion):\(input.source.sentenceIndex):\(word.id)"
            if !collectionReceipts.contains(receipt) {
                try await collect(word.id, input.source)
                try validate(request)
                collectionReceipts.insert(receipt)
            }
            let row = try await readNotebook(word.id)
            try validate(request)
            guard let row = row, row.id == word.id else { throw APIError.invalidResponse }
            notebookWord = row
            requiresRefresh = false
        } catch is CancellationError {
            guard generation == request else { return }
            requiresRefresh = true
        } catch {
            guard generation == request else { return }
            requiresRefresh = true
            notebookError = "生词本状态未确认：\(error.localizedDescription)"
        }
    }

    func toggleFavorite() async {
        guard let row = notebookWord else { return }
        await perform(row.favorite ? .unfavorite : .favorite)
    }

    func markMastered() async { await perform(.master) }

    private func perform(_ action: NotebookAction) async {
        guard canMutate, var row = notebookWord, action.isAvailable(for: row) else { return }
        let request = generation
        isUpdatingNotebook = true
        notebookError = nil
        defer { if generation == request { isUpdatingNotebook = false } }
        do {
            if let status = action.status {
                let response = try await updateStatus(row, status)
                try validate(request)
                guard response.wordId == row.id, response.status == status else { throw APIError.invalidResponse }
                row.status = response.status
                row.version = response.version
            } else {
                try await updateFlag(row.id, action)
                try validate(request)
                // 后端 PATCH 只改变 favorite，不递增 version，也不覆盖 mistaken、状态或 FSRS。
                row.favorite = action == .favorite
            }
            notebookWord = row
        } catch {
            guard generation == request else { return }
            // 网络失败可能只是回执丢失；不猜测成功，也不继续携带旧 version 标记掌握。
            requiresRefresh = true
            notebookError = "操作未确认，请刷新生词本状态后重试：\(error.localizedDescription)"
            if !(error is CancellationError) {
                do {
                    let latest = try await readNotebook(row.id)
                    try validate(request)
                    if let latest = latest, latest.id == row.id {
                        notebookWord = latest
                        requiresRefresh = false
                    }
                } catch { /* 保留原错误和刷新入口，不用刷新错误掩盖最初失败的动作。 */ }
            }
        }
    }

    /// 关闭只让本卡的请求失效；模型既不持有也不操作课文播放器。
    func close() {
        generation = UUID()
        isLoading = false
        isUpdatingNotebook = false
    }

    private func validate(_ request: UUID) throws {
        try Task.checkCancellation()
        guard generation == request else { throw CancellationError() }
    }

    private static func exactKey(_ text: String) -> String {
        // 与后端 WordIdentity 一致：首尾去空白、NFC、忽略大小写；内部空格和标点保持精确。
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func readWord(id: String, service: NotebookService) async throws -> NotebookWord? {
        // 当前没有 GET 单个用户词条接口。自动收藏后通常在 favorite 第一页即可找到；
        // 原始 favorite 包含已掌握词，不能套用 Notebook 页面排除 mastered 的展示筛选。
        // 其他分类用于写入回执丢失后的恢复；不伪造 version=0 或请求不存在的 endpoint。
        for filter in NotebookQueryFilter.allCases {
            var cursor = "0"
            var seen: Set<String> = []
            while seen.insert(cursor).inserted {
                try Task.checkCancellation()
                let page = try await service.words(filter: filter, afterId: cursor)
                if let row = page.items.first(where: { $0.id == id }) { return row }
                guard let next = page.nextAfterId else { break }
                cursor = next
                // 重复游标代表服务端分页异常，不能把不完整读取误判为不存在。
                if seen.contains(cursor) { throw APIError.invalidResponse }
            }
        }
        return nil
    }
}

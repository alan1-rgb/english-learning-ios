import Combine
import Foundation

/// 词典 DTO 只有共享词义，没有个人收藏和掌握状态，因此这里单独读取当前账号的状态。
/// 所有接口仍使用现有协议；不把“没有读到状态”当作“未收藏”，也不借用正式评分接口。
@MainActor
final class DictionaryNotebookStateModel: ObservableObject {
    @Published private(set) var favorite = false
    @Published private(set) var mastered = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var isBusy = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var notice: String?

    // 保存真实词本行以复用权威版本；nil 只代表四种分类内未找到，不代表版本一定为零。
    private var notebookWord: NotebookWord?
    private let wordID: String
    private let dictionary: DictionaryService
    private let notebook: NotebookService
    private let source: DictionaryLessonSource?

    init(wordID: String, service: DictionaryService, source: DictionaryLessonSource? = nil) {
        self.wordID = wordID
        dictionary = service
        notebook = NotebookService(client: service.client)
        self.source = source
    }

    func load() async {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        defer { isBusy = false }
        do {
            // 复用与课文点词卡相同的原始分类查询，不从大整数 ID 推算分页游标。
            let row = try await notebook.wordState(id: wordID)
            try Task.checkCancellation()
            notebookWord = row
            favorite = row?.favorite ?? false
            mastered = row?.status == .mastered
            hasLoaded = true
        } catch is CancellationError {
            hasLoaded = false
        } catch {
            hasLoaded = false
            errorMessage = "单词状态加载失败：\(error.localizedDescription)"
        }
    }

    func toggleFavorite() async {
        guard hasLoaded, !isBusy else { return }
        let target = !favorite
        await save {
            if target, let source = self.source {
                // 从课文进入时继续保留原句关联，不能改成只写 favorite 的普通收藏。
                try await self.dictionary.collect(wordID: self.wordID, source: source)
            } else {
                try await self.notebook.updateFlag(wordId: self.wordID, action: target ? .favorite : .unfavorite)
            }
            try Task.checkCancellation()
            self.favorite = target
            self.notebookWord?.favorite = target
            self.notice = target ? "已收藏到生词本。" : "已取消收藏。"
        }
    }

    func markMastered() async {
        guard hasLoaded, !isBusy, !mastered else { return }
        await save {
            let version: Int64
            if let row = self.notebookWord {
                // 已归类词直接使用词本返回的版本，与课文卡片和生词本操作保持一致。
                version = row.version
            } else {
                // 未归类词不能伪造版本；preview 是无副作用的读取，不创建学习事件或消耗额度。
                let preview = try await StudyService(client: self.dictionary.client).preview(wordId: self.wordID)
                guard preview.wordId == self.wordID else { throw APIError.invalidResponse }
                version = preview.version
            }
            let result = try await self.notebook.updateStatus(
                wordId: self.wordID, expectedVersion: version, status: .mastered
            )
            try Task.checkCancellation()
            guard result.wordId == self.wordID, result.status == .mastered,
                  result.version > version else { throw APIError.invalidResponse }
            self.mastered = true
            self.notebookWord?.status = .mastered
            self.notebookWord?.version = result.version
            self.notice = "已标记掌握。"
        }
    }

    private func save(_ operation: () async throws -> Void) async {
        isBusy = true
        errorMessage = nil
        notice = nil
        defer { isBusy = false }
        do {
            try await operation()
        } catch {
            // 冲突、取消或丢失回执都可能让本地状态过期。先要求重新读取，绝不自动重复写入。
            hasLoaded = false
            errorMessage = "操作未确认，请刷新单词状态后重试：\(error.localizedDescription)"
        }
    }
}

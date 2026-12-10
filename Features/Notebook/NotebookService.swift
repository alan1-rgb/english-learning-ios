import Foundation

/// 笔记本的所有网络请求绑定进入页面时的账号，旧页面不能借用新账号凭据。
struct NotebookService {
    let client: APIClient
    static let pageLimit = 50

    init(client: APIClient) {
        self.client = client.scopedToCurrentSession()
    }

    // 网络层保留 paused 原始查询，页面层负责将它归并到生词页签。
    func words(filter: NotebookQueryFilter, afterId: String = "0") async throws -> NotebookPage {
        try await client.send(path: "api/v1/me/words", queryItems: [
            URLQueryItem(name: "filter", value: filter.rawValue),
            URLQueryItem(name: "afterId", value: afterId),
            URLQueryItem(name: "limit", value: String(Self.pageLimit))
        ])
    }

    /// 与课文点词卡保持同一读取规则：没有单词状态端点时，按原始分类和服务端游标寻找。
    /// 收藏原始流包含已掌握词，不能套用页面的 contains 筛选；游标只原样回传，不从 ID 推算。
    func wordState(id: String) async throws -> NotebookWord? {
        try validateID(id)
        for filter in NotebookQueryFilter.allCases {
            var cursor = "0"
            var seen: Set<String> = []
            while seen.insert(cursor).inserted {
                try Task.checkCancellation()
                let page = try await words(filter: filter, afterId: cursor)
                if let word = page.items.first(where: { $0.id == id }) { return word }
                guard let next = page.nextAfterId else { break }
                // 循环游标意味着尚未完整读取，必须报错，不能误报“该单词未收藏”。
                guard !seen.contains(next) else { throw APIError.invalidResponse }
                cursor = next
            }
        }
        return nil
    }

    func counts() async throws -> NotebookCounts {
        try await client.send(path: "api/v1/me/words/counts")
    }

    func updateStatus(word: NotebookWord, status: NotebookStatus) async throws -> NotebookStatusResponse {
        try await updateStatus(wordId: word.id, expectedVersion: word.version, status: status)
    }

    /// 词典中尚未归类的词只能从只读预览取得版本；与列表状态写入仍共用同一个接口。
    /// 调用方必须提供服务器返回的版本，不能因为词本未找到单词就猜测 version=0。
    func updateStatus(wordId: String, expectedVersion: Int64, status: NotebookStatus) async throws -> NotebookStatusResponse {
        struct Body: Encodable {
            let status: NotebookStatus
            let expectedVersion: Int64
        }
        try validateID(wordId)
        return try await client.send(
            path: "api/v1/me/words/\(wordId)/status", method: .put,
            body: Body(status: status, expectedVersion: expectedVersion), keyEncodingStrategy: .useDefaultKeys
        )
    }

    func updateFlag(wordId: String, action: NotebookAction) async throws {
        struct Body: Encodable {
            let favorite: Bool
        }
        try validateID(wordId)
        guard action == .favorite || action == .unfavorite else {
            throw APIError.invalidRequest("状态操作必须使用 status 接口。")
        }
        // 书签只修改 favorite，不顺带清除错词、恢复暂停或重置掌握状态。
        try await client.sendIgnoringResponse(
            path: "api/v1/me/words/\(wordId)", method: .patch,
            body: Body(favorite: action == .favorite)
        )
    }

    private func validateID(_ id: String) throws {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw APIError.invalidRequest("单词 ID 无效。")
        }
    }
}

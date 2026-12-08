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

    func counts() async throws -> NotebookCounts {
        try await client.send(path: "api/v1/me/words/counts")
    }

    func updateStatus(word: NotebookWord, status: NotebookStatus) async throws -> NotebookStatusResponse {
        struct Body: Encodable {
            let status: NotebookStatus
            let expectedVersion: Int64
        }
        try validateID(word.id)
        return try await client.send(
            path: "api/v1/me/words/\(word.id)/status", method: .put,
            body: Body(status: status, expectedVersion: word.version), keyEncodingStrategy: .useDefaultKeys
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

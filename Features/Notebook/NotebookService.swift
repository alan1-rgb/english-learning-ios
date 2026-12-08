import Foundation

/// 笔记本的所有网络请求绑定进入页面时的账号，旧页面不能借用新账号凭据。
struct NotebookService {
    let client: APIClient
    static let pageLimit = 50

    init(client: APIClient) {
        self.client = client.scopedToCurrentSession()
    }

    func words(filter: NotebookFilter, afterId: String = "0") async throws -> NotebookPage {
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
            let favorite: Bool?
            let mistaken: Bool?
        }
        try validateID(wordId)
        guard action == .unfavorite || action == .clearMistaken else {
            throw APIError.invalidRequest("状态操作必须使用 status 接口。")
        }
        // Optional 未赋值的属性不会被编码；每次 PATCH 只发送用户刚修改的那一个标记。
        try await client.sendIgnoringResponse(
            path: "api/v1/me/words/\(wordId)", method: .patch,
            body: Body(favorite: action == .unfavorite ? false : nil,
                       mistaken: action == .clearMistaken ? false : nil)
        )
    }

    private func validateID(_ id: String) throws {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw APIError.invalidRequest("单词 ID 无效。")
        }
    }
}

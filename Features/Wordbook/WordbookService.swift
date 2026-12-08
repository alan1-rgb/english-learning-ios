import Foundation

/// 生词本只描述业务路径，鉴权、HTTP 错误与空正文响应仍由现有 APIClient 处理。
/// 创建时绑定登录会话，避免旧页面在切换账号后使用新账号的凭据提交修改。
struct WordbookService {
    let client: APIClient
    static let pageLimit = 50

    init(client: APIClient) {
        self.client = client.scopedToCurrentSession()
    }

    func books() async throws -> [Wordbook] {
        try await client.send(path: "api/v1/books")
    }

    /// 课文收藏写入个人 favorite 标记，不是任意自建词书；用对应列表接口才能读回真实收藏。
    func favorites(afterId: String?) async throws -> WordbookFavoritesPage {
        var query = [URLQueryItem(name: "filter", value: "favorite"),
                     URLQueryItem(name: "limit", value: String(Self.pageLimit))]
        if let afterId = afterId {
            try validateID(afterId)
            query.append(URLQueryItem(name: "afterId", value: afterId))
        }
        return try await client.send(path: "api/v1/me/words", queryItems: query)
    }

    func create(name: String) async throws -> Wordbook {
        struct Body: Encodable { let name: String }
        return try await client.send(
            path: "api/v1/books", method: .post, body: Body(name: name),
            keyEncodingStrategy: .useDefaultKeys
        )
    }

    func select(bookId: String, enabled: Bool, priority: Int) async throws {
        struct Body: Encodable {
            let enabled: Bool
            let newWordPriority: Int
        }
        try validateID(bookId)
        try await client.sendIgnoringResponse(
            path: "api/v1/me/books/\(bookId)", method: .put,
            body: Body(enabled: enabled, newWordPriority: priority)
        )
    }

    func words(bookId: String, afterId: String?, tag: String?) async throws -> WordbookPage {
        try validateID(bookId)
        var query = [URLQueryItem(name: "limit", value: String(Self.pageLimit))]
        // 游标仅原样回传，不能用最后一个词的 ID 替代服务器的 nextAfterId。
        if let afterId = afterId { query.append(URLQueryItem(name: "afterId", value: afterId)) }
        if let tag = tag, !tag.isEmpty { query.append(URLQueryItem(name: "tag", value: tag)) }
        return try await client.send(path: "api/v1/books/\(bookId)/words", queryItems: query)
    }

    func search(query: String) async throws -> [WordbookWord] {
        // 任务约定 q，但当前 VocabularyController 要求 query；同值传两者兼容现有部署。
        // 两个参数均由 URLQueryItem 编码，包含 &、+ 等字符时也不会拆成其他查询参数。
        try await client.send(
            path: "api/v1/words", queryItems: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "query", value: query)
            ]
        )
    }

    func add(bookId: String, wordId: String) async throws {
        try validateID(bookId)
        try validateID(wordId)
        try await client.sendIgnoringResponse(path: "api/v1/books/\(bookId)/words/\(wordId)", method: .put)
    }

    func remove(bookId: String, wordId: String) async throws {
        try validateID(bookId)
        try validateID(wordId)
        try await client.sendIgnoringResponse(path: "api/v1/books/\(bookId)/words/\(wordId)", method: .delete)
    }

    private func validateID(_ value: String) throws {
        // ID 参与路径拼接，只接受后端约定的十进制字符串，阻止斜杠、问号改变目标接口。
        guard !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw APIError.invalidRequest("词书或单词 ID 无效。")
        }
    }
}

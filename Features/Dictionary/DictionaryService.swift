import Foundation

/// 查词页、将来的课文选词和闪卡入口共用这个服务；所有请求绑定创建时的登录会话。
struct DictionaryService {
    let client: APIClient

    init(client: APIClient) {
        self.client = client.scopedToCurrentSession()
    }

    func search(query: String) async throws -> [DictionaryWord] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return try await client.send(path: "api/v1/words", queryItems: [
            URLQueryItem(name: "q", value: query),
            // 当前可参考的 Web/后端版本仍要求 query；同一次 GET 携带等值别名，兼容部署滚动升级。
            // 不做第二次请求，也不在客户端重试有道或自行还原词形。
            URLQueryItem(name: "query", value: query)
        ])
    }

    /// 标签名和计数直接采用服务端共享词库统计，不从搜索结果或本机收藏重新计算。
    func tags() async throws -> DictionaryTagsResponse {
        try await client.send(path: "api/v1/word-tags")
    }

    /// 首屏明确使用 afterId=0；后续原样回传服务端游标，不拿最后一行的 ID 猜下一页。
    /// nil 标签表示浏览全部，只有用户点选标签时才发送 tag；特殊字符交给 URLQueryItem 编码。
    func browse(tag: String?, afterId: String = "0") async throws -> DictionaryBrowsePage {
        var query = [URLQueryItem(name: "afterId", value: afterId),
                     URLQueryItem(name: "limit", value: "50")]
        if let tag = tag { query.append(URLQueryItem(name: "tag", value: tag)) }
        return try await client.send(path: "api/v1/words/browse", queryItems: query)
    }

    func word(id: String) async throws -> DictionaryWord {
        try validate(id: id)
        return try await client.send(path: "api/v1/words/\(id)")
    }

    func pronunciation(id: String, accent: DictionaryAccent) async throws -> URL {
        try validate(id: id)
        // W2 返回真人音频；APIClient 携带 Bearer 下载到临时文件，凭据不会交给远端音频 URL。
        return try await client.download(path: "api/v1/words/\(id)/pronunciation",
                                         queryItems: [URLQueryItem(name: "accent", value: accent.rawValue)])
    }

    /// 与 Web 阅读查词使用同一个 PUT：服务端在事务内加入生词收藏，并记录课文句子来源。
    /// 不提交原文或翻译，避免客户端内容覆盖服务端保存的材料；重复 PUT 可以安全重试。
    func collect(wordID: String, source: DictionaryLessonSource) async throws {
        try validate(id: wordID)
        try validate(id: source.lessonId)
        guard (1...100).contains(source.contentVersion), (0...199).contains(source.sentenceIndex) else {
            throw APIError.invalidRequest("课文版本或句子索引无效，请刷新课文。")
        }
        struct Body: Encodable {
            let contentVersion: Int
            let sentenceIndex: Int
        }
        try await client.sendIgnoringResponse(
            path: "api/v1/lessons/\(source.lessonId)/words/\(wordID)", method: .put,
            body: Body(contentVersion: source.contentVersion, sentenceIndex: source.sentenceIndex)
        )
    }

    private func validate(id: String) throws {
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int64(id), number > 0 else {
            throw APIError.invalidRequest("单词 ID 无效。")
        }
    }
}

import Foundation

/// 所有学习请求复用 APIClient 的 Bearer、错误分类与 401 通知；不建立另一套网络栈。
struct StudyService {
    let client: APIClient
    // 后端正式队列最多返回 100 项，没有总量字段；到期列表达到上限时 UI 必须显示“100+”。
    static let pageLimit = 100

    func queue() async throws -> StudyQueue {
        try await client.send(
            path: "api/v1/study/queue",
            queryItems: [URLQueryItem(name: "limit", value: String(Self.pageLimit))]
        )
    }

    func due() async throws -> StudyQueue {
        try await client.send(
            path: "api/v1/study/due",
            queryItems: [URLQueryItem(name: "limit", value: String(Self.pageLimit))]
        )
    }

    func preview(wordId: String) async throws -> StudyPreview {
        // wordId 来自后端 DTO；先限制为十进制 ID，防止意外把路径片段作为单词 ID 发出。
        guard !wordId.isEmpty, wordId.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw APIError.invalidRequest("单词 ID 无效。")
        }
        return try await client.send(path: "api/v1/study/cards/\(wordId)/preview")
    }

    func word(wordId: String) async throws -> StudyWord {
        // 音标和完整释义由词详情提供，不能从精简队列 DTO 推测不存在的字段。
        guard !wordId.isEmpty, wordId.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw APIError.invalidRequest("单词 ID 无效。")
        }
        return try await client.send(path: "api/v1/words/\(wordId)")
    }

    /// 初次判定和纠错使用同一个无计分接口；不传 Idempotency-Key，也不更新复习排期。
    func practice(_ request: StudySpellingPracticeRequest) async throws -> StudySpellingPracticeResult {
        try await client.send(
            path: "api/v1/study/spelling/practice", method: .post, body: request,
            keyEncodingStrategy: .useDefaultKeys
        )
    }

    /// 正式拼写与闪卡共用鉴权和错误处理，但必须发送到独立的拼写端点。
    func spelling(_ request: StudySpellingRequest, idempotencyKey: UUID) async throws -> StudyReviewResult {
        try await client.send(
            path: "api/v1/study/spelling", method: .post, body: request,
            keyEncodingStrategy: .useDefaultKeys, idempotencyKey: idempotencyKey
        )
    }

    func review(_ request: StudyReviewRequest, idempotencyKey: UUID) async throws -> StudyReviewResult {
        try await client.send(
            path: "api/v1/reviews", method: .post, body: request,
            keyEncodingStrategy: .useDefaultKeys, idempotencyKey: idempotencyKey
        )
    }
}

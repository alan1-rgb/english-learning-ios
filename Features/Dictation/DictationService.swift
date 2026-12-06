import Foundation

/// 听写服务沿用课文登录会话；即使页面在换账号后还持有服务，也不能使用新账号的 token。
struct DictationService {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client.scopedToCurrentSession()
    }

    func submit(lessonId: String, submission: DictationSubmission) async throws -> DictationAttempt {
        try Self.validateID(lessonId)
        try submission.body.validate()
        // 后端使用 camelCase，且只接收这三个字段；参考原文和客户端判分均不上传。
        return try await client.send(
            path: "api/v1/lessons/\(lessonId)/dictation-attempts", method: .post,
            body: submission.body, keyEncodingStrategy: .useDefaultKeys,
            idempotencyKey: submission.idempotencyKey
        )
    }

    func history(lessonId: String) async throws -> [DictationAttempt] {
        try Self.validateID(lessonId)
        return try await client.send(path: "api/v1/lessons/\(lessonId)/dictation-attempts")
    }

    func summary() async throws -> DictationSummary {
        try await client.send(path: "api/v1/me/listening/summary")
    }

    private static func validateID(_ id: String) throws {
        // ID 是服务端的正十进制 long；保留字符串，不经过 Double，避免大整数精度丢失。
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int64(id), value > 0 else {
            throw APIError.invalidRequest("课文 ID 无效。")
        }
    }
}

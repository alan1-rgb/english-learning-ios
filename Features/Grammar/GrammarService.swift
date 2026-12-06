import Foundation

/// 绑定进入页面时的账号；旧页面即使残留，也不能在换账号后借用新的 token 提交成绩。
struct GrammarService {
    let client: APIClient

    init(client: APIClient) { self.client = client.scopedToCurrentSession() }

    func points() async throws -> [GrammarPointSummary] {
        try await client.send(path: "api/v1/grammar-points")
    }

    func point(id: String) async throws -> GrammarPoint {
        try validateID(id)
        return try await client.send(path: "api/v1/grammar-points/\(id)")
    }

    func summary() async throws -> [GrammarSummary] {
        try await client.send(path: "api/v1/me/grammar/summary")
    }

    func submit(exerciseId: String, answer: String, version: Int, key: UUID) async throws -> GrammarAttempt {
        struct Body: Encodable { let answer: String }
        try validateID(exerciseId)
        return try await client.send(
            path: "api/v1/grammar-exercises/\(exerciseId)/attempts", method: .post,
            body: Body(answer: answer), keyEncodingStrategy: .useDefaultKeys,
            idempotencyKey: key, headers: ["X-Exercise-Version": String(version)]
        )
    }

    private func validateID(_ id: String) throws {
        // ID 只能是十进制字符串，防止斜杠或查询符改变业务路径。
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            throw APIError.invalidRequest("语法点或练习 ID 无效。")
        }
    }
}

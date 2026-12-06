import Foundation

/// 列表、场景和历史统一复用现有 Bearer 客户端，不接入发送、重试轮次或 SSE。
struct ChatService {
    private static let path = "api/v1/ai/conversations"
    private let client: APIClient

    init(client: APIClient) {
        // 固定登录代次；即使旧页面的任务晚到，也不能用下一账号的 token 请求上一账号的数据。
        self.client = client.scopedToCurrentSession()
    }

    func conversations() async throws -> [ChatConversationSummary] {
        try await client.send(path: Self.path)
    }

    func scenarios() async throws -> [ChatScenario] {
        try await client.send(path: "\(Self.path)/scenarios")
    }

    func capabilities() async throws -> ChatCapabilities {
        try await client.send(path: "\(Self.path)/capabilities")
    }

    func conversation(id: String) async throws -> ChatConversationDetail {
        try Self.validateID(id)
        let detail: ChatConversationDetail = try await client.send(path: "\(Self.path)/\(id)")
        // 防止服务端或缓存返回了另一会话；不能在当前标题下展示不相符的历史。
        guard detail.id == id else { throw APIError.invalidResponse }
        return detail
    }

    func createConversation(scenarioId: String, idempotencyKey: UUID) async throws -> ChatConversationDetail {
        guard !scenarioId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, scenarioId.count <= 64 else {
            throw APIError.invalidRequest("请选择有效的对话场景。")
        }
        struct Create: Encodable { let scenarioId: String }
        // 后端要求 camelCase 和幂等键；默认 snake_case 编码会把 scenarioId 错写成 scenario_id。
        return try await client.send(
            path: Self.path, method: .post, body: Create(scenarioId: scenarioId),
            keyEncodingStrategy: .useDefaultKeys, idempotencyKey: idempotencyKey
        )
    }

    func downloadAudio(id: String) async throws -> URL {
        try Self.validateID(id)
        // 只根据 ID 构造本站媒体路径，不把 Bearer 发送到 DTO 中可能被篡改的任意 URL。
        return try await client.download(path: "\(Self.path)/media/\(id)/content")
    }

    func downloadImage(id: String) async throws -> URL {
        try Self.validateID(id)
        return try await client.download(path: "\(Self.path)/media/\(id)/content", accept: "image/*")
    }

    private static func validateID(_ id: String) throws {
        // 会话与附件都可能使用 UUID；允许路径安全的 ASCII 标识符，不沿用课文的纯数字校验。
        guard !id.isEmpty, id.count <= 100,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw APIError.invalidRequest("对话或附件 ID 无效。")
        }
    }
}

import Foundation

/// 绑定进入模块时的会话，旧页面不能在用户换账号后借用新 token 读取或保存练习。
struct SpeakingTasksService {
    let client: APIClient

    init(client: APIClient) { self.client = client.scopedToCurrentSession() }

    var ttsService: TTSService { TTSService(client: client) }

    func tasks() async throws -> [SpeakingTask] {
        try await client.send(path: "api/v1/speaking-tasks")
    }

    func completions() async throws -> [SpeakingTaskCompletion] {
        try await client.send(path: "api/v1/me/speaking-task-completions")
    }

    func complete(taskId: String, body: SpeakingTaskCompletionRequest, key: UUID) async throws -> SpeakingTaskCompletion {
        // 模板 ID 是 daily-cafe 这样的 slug，不是完成记录的十进制 ID。
        // 仅允许安全路径字符，避免斜杠、查询符或转义序列把请求导向其他端点。
        guard !taskId.isEmpty, taskId.allSatisfy({
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
        }) else { throw APIError.invalidRequest("口语任务 ID 无效。") }
        guard body.isValid else { throw APIError.invalidRequest("请选择 1–5 的自评，并将复盘笔记控制在 2000 字以内。") }
        // 显式保留 camelCase，正文只包含版本、自评和原始笔记，不附加客户端评分。
        return try await client.send(
            path: "api/v1/speaking-tasks/\(taskId)/completions", method: .post,
            body: body, keyEncodingStrategy: .useDefaultKeys, idempotencyKey: key
        )
    }
}

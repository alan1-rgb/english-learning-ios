import Foundation

/// 列表、历史和流式回合共用本次登录的 Bearer 客户端；发送失败不在网络层自动重试。
struct ChatService {
    private static let path = "api/v1/ai/conversations"
    // 模块内的口语任务入口需要复用聊天的客户端，才能沿用同一个服务器、登录凭据和会话代次。
    // 保留为不可重新赋值的 let；创建其他服务时不要另建客户端，否则可能丢失当前登录状态。
    let client: APIClient

    init(client: APIClient) {
        // 固定登录代次；即使旧页面的任务晚到，也不能用下一账号的 token 请求上一账号的数据。
        self.client = client.scopedToCurrentSession()
    }

    func conversations() async throws -> [ChatConversationSummary] {
        try await client.send(path: Self.path)
    }

    /// DELETE 成功可以没有响应正文；网络层确认成功后，列表模型才移除对应行。
    func deleteConversation(id: String) async throws {
        try Self.validateID(id)
        try await client.sendIgnoringResponse(path: "\(Self.path)/\(id)", method: .delete)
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

    var ttsService: TTSService { TTSService(client: client) }

    /// 后端 0.2 的订阅入口不在 /ai 下；lastSeq 只由成功应用事件的同步器维护。
    /// clientId 与发送请求头使用同一页面 UUID，重连不更换，其他设备则拥有独立 UUID。
    func events(conversationID: String, lastSeq: Int64?, clientID: UUID) throws -> SSEConnection {
        try Self.validateID(conversationID)
        if let lastSeq = lastSeq, !(0...9_007_199_254_740_991).contains(lastSeq) {
            throw APIError.invalidRequest("事件序号必须为非负安全整数。")
        }
        return client.sseClient.connection(
            path: "api/v1/conversations/\(conversationID)/events",
            queryItems: [URLQueryItem(name: "clientId", value: clientID.uuidString)],
            lastSeq: lastSeq.map { String($0) }
        )
    }

    /// 幂等请求必须保留原正文，不能在重试时 trim 或重新读取输入框里的新文字。
    func sendTurn(conversationID: String, text: String, key: UUID, audioID: String? = nil,
                  imageIDs: [String] = [], clientID: UUID? = nil,
                  replyLanguage: ChatReplyLanguage = .english) throws -> AsyncStream<Result<SSEEvent, APIError>> {
        try Self.validateID(conversationID)
        // 图片引用必须是规范的小写 UUID，且顺序参与服务端幂等比较；不能自动排序或去重。
        guard imageIDs.count <= 5, Set(imageIDs).count == imageIDs.count,
              imageIDs.allSatisfy(Self.isImageID) else {
            throw APIError.invalidRequest("每轮最多发送 5 张不同图片，图片引用必须有效。")
        }
        guard (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageIDs.isEmpty),
              text.utf16.count <= 2_000 else {
            throw APIError.invalidRequest("请输入正文或选择图片，正文不得超过 2000 个 UTF-16 单位。")
        }
        // 语音先经二进制转写接口保存附件；回合必须同时提交转写正文和原 audioId。
        // 同一失败回合重试时沿用这两个值，不能退化成一条纯文字消息。
        if let audioID = audioID { try Self.validateID(audioID) }
        struct Send: Encodable {
            let text: String
            let imageIds: [String]
            let audioId: String?
            // 只编码调用方已经冻结的语言，重试时不能重新读取本机偏好。
            let replyLanguage: String
        }
        return client.sseClient.stream(
            path: "\(Self.path)/\(conversationID)/turns/stream", method: .post,
            body: try JSONEncoder().encode(Send(text: text, imageIds: imageIDs, audioId: audioID,
                                               replyLanguage: replyLanguage.rawValue)),
            idempotencyKey: key, conversationClientID: clientID
        )
    }

    /// 已保存轮次使用自己的重试入口，无正文也不生成新的幂等键。
    /// 服务端负责判断 pending 租约是否可接手；客户端不根据本地时钟猜测。
    func retryTurn(conversationID: String, turnID: String,
                   clientID: UUID? = nil) throws -> AsyncStream<Result<SSEEvent, APIError>> {
        try Self.validateID(conversationID)
        try Self.validateID(turnID)
        // 重试也会生成正文，所以必须沿用订阅的页面标识，避免同时收到两份预览。
        return client.sseClient.stream(
            path: "\(Self.path)/\(conversationID)/turns/\(turnID)/retry/stream", method: .post,
            conversationClientID: clientID
        )
    }

    /// mode=text 只做 ASR；默认 voice 的 Gemini→ASR 回落完全由服务器处理。
    /// 不给此接口附加幂等承诺，也不自动重试，失败后由用户决定是否重新上传。
    func transcribe(fileURL: URL, mode: ChatTranscriptionMode) async throws -> ChatTranscription {
        let multipart = try ChatAudioMultipart.make(fileURL: fileURL)
        return try await client.sendMultipart(
            path: "\(Self.path)/transcription", body: multipart.body, boundary: multipart.boundary,
            queryItems: mode == .text ? [URLQueryItem(name: "mode", value: "text")] : [], timeout: 90
        )
    }

    func downloadAudio(id: String) async throws -> URL {
        try Self.validateID(id)
        // 只根据 ID 构造本站媒体路径，不把 Bearer 发送到 DTO 中可能被篡改的任意 URL。
        return try await client.download(path: "\(Self.path)/media/\(id)/content")
    }

    /// 上传不带幂等键，也不自动重传。收到有效引用之后才允许将图片附加到回合。
    func uploadImage(data: Data, progress: @escaping @Sendable (Double) -> Void) async throws -> ChatImage {
        let multipart = try ChatImageMultipart.make(data: data)
        let image: ChatImage = try await client.sendMultipart(
            path: "\(Self.path)/images", body: multipart.body, boundary: multipart.boundary,
            timeout: 90, uploadProgress: progress
        )
        guard Self.isImageID(image.id), image.contentType.lowercased().hasPrefix("image/") else {
            throw APIError.invalidResponse
        }
        return image
    }

    private static func isImageID(_ id: String) -> Bool {
        UUID(uuidString: id)?.uuidString.lowercased() == id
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

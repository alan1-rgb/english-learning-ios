import Foundation

/// 复用应用的鉴权、错误处理和会话隔离；业务服务不调用模型提供商，也不保存密钥。
struct ExamplesService {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client.scopedToCurrentSession()
    }

    var ttsService: TTSService { TTSService(client: client) }

    func capability() async throws -> ExamplesCapability {
        try await client.send(path: "api/v1/ai/capabilities")
    }

    func generate(target: ExamplesTarget) async throws -> ExamplesResponse {
        // 在编码、网络之前校验完整性；服务端仍负责实际存在性、版本和所有权校验。
        let body = try target.requestBody()
        return try await client.send(path: "api/v1/ai/examples", method: .post, body: body,
                                     keyEncodingStrategy: .useDefaultKeys)
    }
}

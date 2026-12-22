import Foundation

/// 复用应用的鉴权、错误处理和会话隔离；业务服务不调用模型提供商，也不保存密钥。
struct ExamplesService {
    private let client: APIClient
    /// 可选会话内能力缓存（仅由 `LessonsService` 注入，单测直接构造时为 nil 不缓存）。
    private let sessionCache: LessonsSessionCache?

    init(client: APIClient, sessionCache: LessonsSessionCache? = nil) {
        self.client = client.scopedToCurrentSession()
        self.sessionCache = sessionCache
    }

    var ttsService: TTSService { TTSService(client: client) }

    func capability() async throws -> ExamplesCapability {
        if let cached = sessionCache?.cachedExamplesCapability() {
            return cached
        }
        let value: ExamplesCapability = try await client.send(path: "api/v1/ai/capabilities")
        // 仅缓存可生成状态的结果；不可用或报错不缓存，保持显式重试有效。
        if value.canGenerate {
            sessionCache?.storeExamplesCapability(value)
        }
        return value
    }

    func generate(target: ExamplesTarget) async throws -> ExamplesResponse {
        // 在编码、网络之前校验完整性；服务端仍负责实际存在性、版本和所有权校验。
        let body = try target.requestBody()
        return try await client.send(path: "api/v1/ai/examples", method: .post, body: body,
                                     keyEncodingStrategy: .useDefaultKeys)
    }
}

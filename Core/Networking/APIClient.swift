import Foundation
import UniformTypeIdentifiers

/// 只负责一次 HTTP 请求及 JSON 转换，不负责登录跳转、token 刷新或自动重试。
/// session 可注入 URLProtocol mock；生产默认地址始终来自 Config.apiBaseURL。
struct APIClient {
    private let session: URLSession
    private let requestBuilder: APIRequestBuilder
    // 注入通知中心可让测试独立观察 401，不干扰其他测试或真实 App 会话。
    private let notificationCenter: NotificationCenter
    private let sessionContext: SessionContext
    private var expectedSessionIdentifier: UUID?

    /// 延迟保存必须绑定创建它的登录会话，不能在换账号后读取新 token 并提交旧进度。
    func scopedToCurrentSession() -> APIClient {
        var scoped = self
        scoped.expectedSessionIdentifier = sessionContext.identifier
        return scoped
    }

    private func checkSession() throws {
        if let expected = expectedSessionIdentifier, expected != sessionContext.identifier {
            throw CancellationError()
        }
    }

    init(
        tokenStore: any TokenStore,
        session: URLSession = APISession.shared,
        baseURL: URL? = Config.apiBaseURL,
        notificationCenter: NotificationCenter = .default,
        sessionContext: SessionContext = .shared
    ) {
        self.notificationCenter = notificationCenter
        self.sessionContext = sessionContext
        self.session = session
        self.requestBuilder = APIRequestBuilder(baseURL: baseURL, tokenStore: tokenStore)
    }

    /// 无请求体的调用，常用于 GET；返回类型由调用方的 Decodable 模型决定。
    func send<Response: Decodable>(
        path: String,
        method: HTTPMethod = .get,
        queryItems: [URLQueryItem] = []
    ) async throws -> Response {
        try await perform(path: path, method: method, queryItems: queryItems, body: nil)
    }

    /// 媒体查询可用 204/空正文或 JSON null 表示尚未绑定文件；其他错误仍交给统一校验。
    func sendOptional<Response: Decodable>(path: String) async throws -> Response? {
        let data = try await performData(path: path, method: .get, queryItems: [], body: nil)
        if data.isEmpty { return nil }
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Response?.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }

    /// 带 JSON 请求体的调用；默认保留已有 snake_case 规则，业务服务可按实际 DTO 显式选择 camelCase。
    func send<Body: Encodable, Response: Decodable>(
        path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem] = [],
        body: Body,
        // 学习 DTO 使用 camelCase；显式选择编码策略，避免影响原有 snake_case 调用。
        keyEncodingStrategy: JSONEncoder.KeyEncodingStrategy = .convertToSnakeCase,
        idempotencyKey: UUID? = nil
    ) async throws -> Response {
        let encodedBody: Data
        do {
            // 每次创建编码器，避免多个并发请求修改共享编码器的配置。
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = keyEncodingStrategy
            encodedBody = try encoder.encode(body)
        } catch {
            throw APIError.encoding(error)
        }
        return try await perform(
            path: path, method: method, queryItems: queryItems, body: encodedBody,
            idempotencyKey: idempotencyKey
        )
    }

    /// 登出接口可以返回空的 204；仍检查 HTTP 和业务错误，但不要求成功响应包含 JSON。
    func sendIgnoringResponse(path: String, method: HTTPMethod) async throws {
        _ = try await performData(path: path, method: method, queryItems: [], body: nil)
    }

    /// 进度保存等 PUT 接口成功时可能没有正文；仍校验状态码，但不强行解码空 JSON。
    func sendIgnoringResponse<Body: Encodable>(
        path: String, method: HTTPMethod, body: Body,
        keyEncodingStrategy: JSONEncoder.KeyEncodingStrategy = .useDefaultKeys
    ) async throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = keyEncodingStrategy
        let data: Data
        do {
            data = try encoder.encode(body)
        } catch {
            throw APIError.encoding(error)
        }
        _ = try await performData(path: path, method: method, queryItems: [], body: data)
    }

    /// 用公开的 URLSession 下载 API 携带 Bearer，AVPlayer 随后读取本机临时文件。
    /// 这样不依赖 AVURLAsset 未公开的 HTTP 头选项，也不会把 token 放入 URL。
    /// 下载直接写磁盘，避免把整段音频逐字节收集进内存；调用者负责删除返回的临时文件。
    func download(path: String) async throws -> URL {
        try checkSession()
        let sessionIdentifier = sessionContext.identifier
        let request = try await requestBuilder.makeRequest(
            path: path, method: .get, queryItems: [], accept: "audio/*, application/octet-stream"
        )
        try checkSession()
        do {
            let (temporaryURL, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: temporaryURL) }
            AuthenticationEvents.reportIfUnauthorized(
                response, request: request, sessionIdentifier: sessionIdentifier, center: notificationCenter
            )
            // 错误页不应交给音频解码器；无需读取可能很大的音频来检查 HTTP 状态。
            try APIResponseValidator.validate(response, data: Data())
            try Task.checkCancellation()
            try checkSession()
            var fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            // 用系统 MIME 映射提供扩展名，帮助 AVFoundation 识别本地音频；不采用服务端文件路径。
            if let mimeType = response.mimeType,
               let fileExtension = UTType(mimeType: mimeType)?.preferredFilenameExtension {
                fileURL.appendPathExtension(fileExtension)
            }
            try FileManager.default.moveItem(at: temporaryURL, to: fileURL)
            return fileURL
        } catch {
            throw APIResponseValidator.transportError(error)
        }
    }

    private func perform<Response: Decodable>(
        path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem],
        body: Data?,
        idempotencyKey: UUID? = nil
    ) async throws -> Response {
        let data = try await performData(
            path: path, method: method, queryItems: queryItems, body: body,
            idempotencyKey: idempotencyKey
        )
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }

    /// JSON 解码和忽略响应体的请求共用传输流程，保证通知、错误分类与单次请求规则一致。
    private func performData(
        path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem],
        body: Data?,
        idempotencyKey: UUID? = nil
    ) async throws -> Data {
        // 在读取 token 前记录代次，期间即使退出并重新登录，响应仍归属原会话。
        try checkSession()
        let sessionIdentifier = sessionContext.identifier
        let request = try await requestBuilder.makeRequest(
            path: path, method: method, queryItems: queryItems, body: body,
            idempotencyKey: idempotencyKey
        )
        try checkSession()
        do {
            // bytes(for:) 在响应头到达时返回；不等整个响应体读完，断流或长响应也不会漏掉 401。
            // 仍然只建立一次请求，收集完整响应体后才做普通 JSON 解码。
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            AuthenticationEvents.reportIfUnauthorized(
                response, request: request, sessionIdentifier: sessionIdentifier, center: notificationCenter
            )
            var data = Data()
            do {
                for try await byte in bytes {
                    try Task.checkCancellation()
                    data.append(byte)
                }
            } catch {
                try Task.checkCancellation()
                // 错误体读取中断时优先保留已知的非 2xx 状态，调用方仍能正确显示登录 401 文案。
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    try APIResponseValidator.validate(response, data: data)
                }
                throw error
            }
            try APIResponseValidator.validate(response, data: data)
            try checkSession()
            return data
        } catch {
            throw APIResponseValidator.transportError(error)
        }
    }
}

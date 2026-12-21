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

    /// SSE 复用当前客户端的连接、鉴权、地址和通知中心，方便业务服务使用同一套网络配置。
    /// 显式传递已绑定的代次：旧 APIClient 即使在换账号后才访问此属性，也不能借用新账号发请求。
    var sseClient: SSEClient {
        SSEClient(
            tokenStore: requestBuilder.tokenStore, session: session, baseURL: requestBuilder.baseURL,
            notificationCenter: notificationCenter, sessionContext: sessionContext,
            expectedSessionIdentifier: expectedSessionIdentifier
        )
    }

    /// 延迟保存必须绑定创建它的登录会话，不能在换账号后读取新 token 并提交旧进度。
    func scopedToCurrentSession() -> APIClient {
        var scoped = self
        // 子服务可能再次请求绑定；已绑定的客户端必须保留原代次，不能借此“升级”为新账号。
        if scoped.expectedSessionIdentifier == nil {
            scoped.expectedSessionIdentifier = sessionContext.identifier
        }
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
        idempotencyKey: UUID? = nil,
        // 业务可附带版本等请求头；默认空字典让已有调用保持原样，不必另建网络客户端。
        headers: [String: String] = [:]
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
            idempotencyKey: idempotencyKey, headers: headers
        )
    }

    /// multipart 的边界和正文由业务服务生成；传输仍复用鉴权、401 通知与会话隔离。
    /// 转写可能等待提供商返回，调用方可显式放宽超时，但不会隐式重试 POST。
    func sendMultipart<Response: Decodable>(
        path: String, body: Data, boundary: String, idempotencyKey: UUID? = nil,
        queryItems: [URLQueryItem] = [], timeout: TimeInterval = 30,
        uploadProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Response {
        let data = try await performData(
            // 聊天转写用 mode=text 选择 ASR，且没有上传幂等承诺；课文调用仍传原来的键。
            path: path, method: .post, queryItems: queryItems, body: body,
            idempotencyKey: idempotencyKey, contentType: "multipart/form-data; boundary=\(boundary)",
            timeout: timeout, uploadProgress: uploadProgress
        )
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw APIError.decoding(error) }
    }

    /// 同步转写需要比普通 GET 更长的等待时间；响应依然使用同一套校验规则。
    func sendLongRunning<Response: Decodable>(path: String) async throws -> Response {
        let data = try await performData(
            path: path, method: .post, queryItems: [], body: nil, timeout: 90
        )
        do { return try JSONDecoder().decode(Response.self, from: data) }
        catch { throw APIError.decoding(error) }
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
    // 聊天图片可显式声明 image/*；现有音频调用不传参数，继续使用原来的 Accept。
    // 发音接口通过 accent 查询参数选择口音；参数统一交给 URLComponents 编码，不能拼进 path。
    func download(path: String, accept: String = "audio/*, application/octet-stream",
                  queryItems: [URLQueryItem] = []) async throws -> URL {
        try checkSession()
        let sessionIdentifier = sessionContext.identifier
        let request = try await requestBuilder.makeRequest(
            path: path, method: .get, queryItems: queryItems, accept: accept
        )
        // 在真正交由 URLSession 创建底层任务前，先同时校验登录代次和任务取消状态；
        // 如果页面已退出或测试会话即将销毁，提前抛出 CancellationError，避免向已失效的 URLSession 创建任务。
        try checkSession()
        try Task.checkCancellation()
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

    /// TTS 专用的增量传输：响应头先校验，正文按小块交给解码器，不等整段音频下载完。
    /// 回调带背压：消费完一块才继续读取，且同一请求始终绑定原登录会话。
    func streamSpeech(
        text: String,
        receive: @escaping (Data) async throws -> Void
    ) async throws {
        struct SpeechBody: Encodable { let text: String }
        try checkSession()
        let sessionIdentifier = sessionContext.identifier
        var request = try await requestBuilder.makeRequest(
            path: "api/v1/tts/speech", method: .post, queryItems: [],
            body: JSONEncoder().encode(SpeechBody(text: text)), accept: "audio/mpeg, audio/wav"
        )
        // 后端 Fish 高峰期生成可能接近 29 秒；35 秒给后端 30 秒时限留出传输余量。
        request.timeoutInterval = 35
        // 同样在启动流式请求前检查取消，防止视图离屏后残留任务访问已失效的会话。
        try checkSession()
        try Task.checkCancellation()
        do {
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            AuthenticationEvents.reportIfUnauthorized(
                response, request: request, sessionIdentifier: sessionIdentifier, center: notificationCenter
            )
            try APIResponseValidator.validate(response, data: Data())
            guard let mime = response.mimeType?.lowercased(), ["audio/mpeg", "audio/wav"].contains(mime) else {
                throw APIError.invalidResponse
            }
            // 4 KiB 已足够装入数帧 MP3；无需等 EOF 就能喂给 AudioFileStream。
            // 上限防止异常服务器无限发送；正文与当前/下一组都只在本轮内存中存在。
            var chunk = Data()
            var received = 0
            for try await byte in bytes {
                try Task.checkCancellation()
                try checkSession()
                received += 1
                guard received <= 25 * 1_024 * 1_024 else { throw APIError.invalidResponse }
                chunk.append(byte)
                if chunk.count == 4_096 {
                    try await receive(chunk)
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            try Task.checkCancellation()
            try checkSession()
            guard received > 0 else { throw APIError.invalidResponse }
            if !chunk.isEmpty { try await receive(chunk) }
        } catch {
            throw APIResponseValidator.transportError(error)
        }
    }

    private func perform<Response: Decodable>(
        path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem],
        body: Data?,
        idempotencyKey: UUID? = nil,
        headers: [String: String] = [:]
    ) async throws -> Response {
        let data = try await performData(
            path: path, method: method, queryItems: queryItems, body: body,
            idempotencyKey: idempotencyKey, headers: headers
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
        idempotencyKey: UUID? = nil,
        headers: [String: String] = [:],
        contentType: String? = nil,
        timeout: TimeInterval = 30,
        uploadProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Data {
        // 在读取 token 前记录代次，期间即使退出并重新登录，响应仍归属原会话。
        try checkSession()
        let sessionIdentifier = sessionContext.identifier
        var request = try await requestBuilder.makeRequest(
            path: path, method: method, queryItems: queryItems, body: body,
            idempotencyKey: idempotencyKey
        )
        // 附加头随同一次请求发送，语法题版本校验仍复用原来的鉴权、取消和错误处理。
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        // 只在显式传入时覆盖 JSON 类型；旧调用保持原有请求格式。
        if let contentType = contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.timeoutInterval = timeout
        // 构造请求头和超时配置后、调用 session.bytes(for:) 之前再次确认任务未被取消；
        // 这样即使调用方刚刚取消了异步任务（例如卡片离屏或测试清理窗口），也不会再向已关闭的 URLSession 建新任务。
        try checkSession()
        try Task.checkCancellation()
        do {
            // bytes(for:) 在响应头到达时返回；不等整个响应体读完，断流或长响应也不会漏掉 401。
            // 仍然只建立一次请求，收集完整响应体后才做普通 JSON 解码。
            // 使用本次任务的 delegate 获取系统实际发送的字节数，不用计时器伪造百分比。
            // 不替换共享 session，已有 URLProtocol 注入、取消及 401 处理因此保持一致。
            let delegate = uploadProgress.map { APIUploadProgressDelegate(report: $0) }
            let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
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

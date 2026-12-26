import Foundation
import UniformTypeIdentifiers

/// 媒体流式请求的响应头元数据：收到 HTTP 响应头后立即交给流式加载器填充内容信息，不等正文下完。
struct MediaStreamHeaders: Sendable {
    /// 服务端返回的 HTTP 状态码（通常为 200 或 206）。
    let statusCode: Int
    /// 标准化后的主 MIME 类型（例如 `audio/mpeg`、`audio/wav`），已去除 `; charset=...` 参数。
    let contentType: String?
    /// 服务端声明的响应体总字节数；未提供 Content-Length 时为 nil。
    let contentLength: Int64?
    /// 服务端是否声明支持字节范围请求（Accept-Ranges: bytes 或状态码 206）。
    let acceptsByteRanges: Bool
    /// 原始 Content-Range 头（仅 206 响应通常包含，例如 `bytes 1024-2047/8192`）。
    let contentRange: String?
}

/// 单段 HTTP Range 媒体响应：供流式加载器在偏移远超已下载前缀时做按需 206 兜底，
/// 也兼容服务端主动降级返回 200 整文件的协议行为。
struct MediaRangeResponse: Sendable {
    let statusCode: Int
    let contentType: String?
    let contentRange: String?
    /// 资源总字节数（优先从 Content-Range 斜杠后解析，200 降级时回退 Content-Length 或正文长度）。
    let totalLength: Int64?
    let data: Data
}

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
        _ = try await sendForData(path: path, method: method, body: body, keyEncodingStrategy: keyEncodingStrategy)
    }

    /// 有些 PUT 只返回 204，有些部署还会回传保存后的记录。把原始响应交给业务层，
    /// 让它在有正文时校验写入结果，同时复用原有的编码、鉴权与 HTTP 错误处理。
    func sendForData<Body: Encodable>(
        path: String, method: HTTPMethod, body: Body,
        keyEncodingStrategy: JSONEncoder.KeyEncodingStrategy = .useDefaultKeys
    ) async throws -> Data {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = keyEncodingStrategy
        let data: Data
        do {
            data = try encoder.encode(body)
        } catch {
            throw APIError.encoding(error)
        }
        return try await performData(path: path, method: method, queryItems: [], body: data)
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

    /// 课文音频渐进流式读取：通过公开 URLSessionDataTask + 任务级 delegate 边收边回调，
    /// 复用统一 Bearer 鉴权、会话代次隔离、401 通知与 MockURLProtocol，不绕过 APISession。
    /// 相比 `session.bytes(for:)` 逐字节异步循环，整块透传大幅减少 CPU 开销，且首块无论大小都能立即触发回调。
    func streamMedia(
        path: String,
        accept: String = "audio/*, application/octet-stream",
        maxBytes: Int64 = 100 * 1_024 * 1_024,
        onHeaders: @escaping @Sendable (MediaStreamHeaders) throws -> Void,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        try await performMediaStream(
            path: path,
            accept: accept,
            rangeHeader: nil,
            maxBytes: maxBytes,
            onHeaders: onHeaders,
            onChunk: onChunk
        )
    }

    /// 课文音频按需单段 Range 读取：发送单段 `Range: bytes=start-end`（不带 If-Range，避免服务端降级 200）。
    /// 允许后端返回 206 Partial Content，也兼容服务端降级返回 200 整文件；同样受 Bearer、会话代次与 401 约束。
    func fetchMediaRange(
        path: String,
        start: Int64,
        end: Int64,
        accept: String = "audio/*, application/octet-stream",
        maxBytes: Int64 = 100 * 1_024 * 1_024
    ) async throws -> MediaRangeResponse {
        // 拒绝非法范围，防止拼出负偏移或倒置区间发送到服务器。
        guard start >= 0, end >= start else {
            throw APIError.invalidRequest("媒体字节范围无效。")
        }
        let state = LockedMediaRangeCollector()
        try await performMediaStream(
            path: path,
            accept: accept,
            rangeHeader: "bytes=\(start)-\(end)",
            maxBytes: maxBytes,
            onHeaders: { headers in
                state.setHeaders(headers)
            },
            onChunk: { chunk in
                state.append(chunk)
            }
        )
        return try state.buildResponse()
    }

    /// 流式下载与单段 Range 读取共用同一套任务创建、取消、鉴权与状态校验流程，防止两条路径出现行为漂移。
    private func performMediaStream(
        path: String,
        accept: String,
        rangeHeader: String?,
        maxBytes: Int64,
        onHeaders: @escaping @Sendable (MediaStreamHeaders) throws -> Void,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        try checkSession()
        let sessionIdentifier = sessionContext.identifier
        var request = try await requestBuilder.makeRequest(
            path: path, method: .get, queryItems: [], accept: accept
        )
        if let rangeHeader = rangeHeader {
            request.setValue(rangeHeader, forHTTPHeaderField: "Range")
        }
        // 大音频弱网下载给足传输时间，避免过早超时打断流式播放。
        request.timeoutInterval = 60
        // 在创建底层 URLSessionDataTask 前再次检查代次与取消状态，防止向已失效会话提交任务。
        try checkSession()
        try Task.checkCancellation()

        let taskBox = LockedMediaTaskBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let delegate = MediaStreamTaskDelegate(
                    request: request,
                    sessionIdentifier: sessionIdentifier,
                    expectedSessionIdentifier: expectedSessionIdentifier,
                    sessionContext: sessionContext,
                    notificationCenter: notificationCenter,
                    maxBytes: maxBytes,
                    onHeaders: onHeaders,
                    onChunk: onChunk,
                    continuation: continuation
                )
                let task = session.dataTask(with: request)
                task.delegate = delegate
                // 如果 Swift Task 在进入 continuation 之前就已经被取消，直接结束并取消底层任务。
                if !taskBox.install(task: task, delegate: delegate) {
                    delegate.markCancelledByCaller()
                    task.cancel()
                    delegate.finishIfNeeded(with: .failure(CancellationError()))
                    return
                }
                task.resume()
            }
        } onCancel: {
            // 外层 Task 被取消时立即中止底层连接，确保 MockURLProtocol.stopLoading 与真实网络套接字立刻释放。
            taskBox.cancel()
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

/// 线程安全地协调 Swift Task 取消与底层 URLSessionDataTask 的生命周期，防止取消竞态。
private final class LockedMediaTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var delegate: MediaStreamTaskDelegate?
    private var isCancelled = false

    /// 绑定底层任务；若外层在绑定前就已取消则返回 false，调用方应立刻结束。
    func install(task: URLSessionDataTask, delegate: MediaStreamTaskDelegate) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled else { return false }
        self.task = task
        self.delegate = delegate
        return true
    }

    /// 标记取消并在锁外中止底层任务，避免在持锁期间触发同步代理回调导致死锁。
    func cancel() {
        lock.lock()
        isCancelled = true
        let currentTask = task
        let currentDelegate = delegate
        task = nil
        delegate = nil
        lock.unlock()
        currentDelegate?.markCancelledByCaller()
        currentTask?.cancel()
    }
}

/// 在单段 Range 请求期间安全收集响应头和字节块，完成后解析出资源总长度。
private final class LockedMediaRangeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var headers: MediaStreamHeaders?
    private var data = Data()

    func setHeaders(_ value: MediaStreamHeaders) {
        lock.lock()
        headers = value
        lock.unlock()
    }

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func buildResponse() throws -> MediaRangeResponse {
        lock.lock()
        let capturedHeaders = headers
        let capturedData = data
        lock.unlock()
        guard let headers = capturedHeaders else {
            throw APIError.invalidResponse
        }
        // 优先从 Content-Range（例如 "bytes 0-1023/8192"）提取总长度；
        // 若服务端降级返回 200 整文件，则回退 Content-Length 或实际收到的完整长度。
        let totalLength = Self.parseTotalLength(from: headers.contentRange)
            ?? headers.contentLength
            ?? (headers.statusCode == 200 ? Int64(capturedData.count) : nil)
        return MediaRangeResponse(
            statusCode: headers.statusCode,
            contentType: headers.contentType,
            contentRange: headers.contentRange,
            totalLength: totalLength,
            data: capturedData
        )
    }

    /// 解析 `bytes start-end/total` 中斜杠后的总字节数；遇到 `*` 或非法数字返回 nil。
    private static func parseTotalLength(from contentRange: String?) -> Int64? {
        guard let contentRange = contentRange,
              let slashIndex = contentRange.lastIndex(of: "/") else { return nil }
        let suffix = contentRange[contentRange.index(after: slashIndex)...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard suffix != "*", let total = Int64(suffix), total > 0 else { return nil }
        return total
    }
}

/// 单个媒体流式任务的 URLSessionDataDelegate：
/// 收到响应头后立即完成 401 报告、HTTP 状态校验与会话代次核对，随后按到达块实时回调给调用方。
private final class MediaStreamTaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let sessionIdentifier: UUID
    private let expectedSessionIdentifier: UUID?
    private let sessionContext: SessionContext
    private let notificationCenter: NotificationCenter
    private let maxBytes: Int64
    private let onHeaders: @Sendable (MediaStreamHeaders) throws -> Void
    private let onChunk: @Sendable (Data) throws -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var recordedError: Error?
    private var wasCancelledByCaller = false
    private var receivedHeaders = false
    private var receivedBytes: Int64 = 0

    init(
        request: URLRequest,
        sessionIdentifier: UUID,
        expectedSessionIdentifier: UUID?,
        sessionContext: SessionContext,
        notificationCenter: NotificationCenter,
        maxBytes: Int64,
        onHeaders: @escaping @Sendable (MediaStreamHeaders) throws -> Void,
        onChunk: @escaping @Sendable (Data) throws -> Void,
        continuation: CheckedContinuation<Void, Error>
    ) {
        self.request = request
        self.sessionIdentifier = sessionIdentifier
        self.expectedSessionIdentifier = expectedSessionIdentifier
        self.sessionContext = sessionContext
        self.notificationCenter = notificationCenter
        self.maxBytes = maxBytes
        self.onHeaders = onHeaders
        self.onChunk = onChunk
        self.continuation = continuation
        super.init()
    }

    func markCancelledByCaller() {
        lock.lock()
        wasCancelledByCaller = true
        lock.unlock()
    }

    /// 保证 continuation 严格只恢复一次，避免竞态触发 Swift 运行时崩溃。
    func finishIfNeeded(with result: Result<Void, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }

    private func isSessionValid() -> Bool {
        if let expected = expectedSessionIdentifier, expected != sessionContext.identifier {
            return false
        }
        return true
    }

    private func recordFailureIfFirst(_ error: Error) {
        lock.lock()
        if recordedError == nil {
            recordedError = error
        }
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        // 收到响应头就上报 401，确保流式长连接或 401 错误也能第一时间触发登录失效处理。
        AuthenticationEvents.reportIfUnauthorized(
            response, request: request, sessionIdentifier: sessionIdentifier, center: notificationCenter
        )
        guard isSessionValid() else {
            recordFailureIfFirst(CancellationError())
            completionHandler(.cancel)
            return
        }
        do {
            try APIResponseValidator.validate(response, data: Data())
        } catch {
            recordFailureIfFirst(error)
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            recordFailureIfFirst(APIError.invalidResponse)
            completionHandler(.cancel)
            return
        }

        let rawContentType = http.value(forHTTPHeaderField: "Content-Type") ?? response.mimeType
        let normalizedType = rawContentType?
            .split(separator: ";")
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .flatMap { $0.isEmpty ? nil : $0 }

        let headerLength = http.value(forHTTPHeaderField: "Content-Length")
            .flatMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .flatMap { $0 > 0 ? $0 : nil }
        let expectedLength: Int64? = headerLength ?? (response.expectedContentLength > 0 ? response.expectedContentLength : nil)
        let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") == true
        let contentRange = http.value(forHTTPHeaderField: "Content-Range")
        let headers = MediaStreamHeaders(
            statusCode: http.statusCode,
            contentType: normalizedType,
            contentLength: expectedLength,
            acceptsByteRanges: acceptRanges || http.statusCode == 206,
            contentRange: contentRange
        )

        lock.lock()
        receivedHeaders = true
        lock.unlock()

        do {
            try onHeaders(headers)
            completionHandler(.allow)
        } catch {
            recordFailureIfFirst(error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        guard isSessionValid() else {
            recordFailureIfFirst(CancellationError())
            dataTask.cancel()
            return
        }

        lock.lock()
        if wasCancelledByCaller || recordedError != nil {
            lock.unlock()
            return
        }
        let incoming = Int64(data.count)
        guard incoming <= maxBytes - receivedBytes else {
            recordedError = APIError.invalidResponse
            lock.unlock()
            dataTask.cancel()
            return
        }
        receivedBytes += incoming
        lock.unlock()

        do {
            try onChunk(data)
        } catch {
            recordFailureIfFirst(error)
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let cancelledByCaller = wasCancelledByCaller
        let explicitError = recordedError
        let hasHeaders = receivedHeaders
        lock.unlock()

        if cancelledByCaller {
            finishIfNeeded(with: .failure(CancellationError()))
        } else if let explicitError = explicitError {
            finishIfNeeded(with: .failure(explicitError))
        } else if !isSessionValid() {
            finishIfNeeded(with: .failure(CancellationError()))
        } else if let error = error {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                finishIfNeeded(with: .failure(CancellationError()))
            } else {
                finishIfNeeded(with: .failure(APIResponseValidator.transportError(error)))
            }
        } else if !hasHeaders {
            finishIfNeeded(with: .failure(APIError.invalidResponse))
        } else {
            finishIfNeeded(with: .success(()))
        }
    }
}

import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// 课文音频流式边下边播会话句柄：
/// - 强持有 `AVURLAsset` 及其 `AVAssetResourceLoaderDelegate`（系统 `resourceLoader` 仅弱引用 delegate）；
/// - 由 `LessonAudioPlayer` 持有并在 `reset()` / `deinit` 时调用 `cancel()`，
///   确保未完成的网络请求立即取消、未提交缓存的 `.part` 临时文件彻底清理，已提交缓存的文件绝不被删除。
final class LessonStreamingAudioHandle: @unchecked Sendable {
    /// 供 `AVPlayerItem` 播放的自定义 scheme 资源（形如 `elmedia://lesson-media/<mediaId>.<ext>`，绝不含 token）。
    let asset: AVURLAsset
    /// 底层流式加载器（供播放器生命周期控制与确定性单元测试直接观测状态）。
    let loader: LessonStreamingMediaLoader

    /// 当前流式任务使用的临时 staging 文件路径（`.part`）。
    var stagingURL: URL { loader.stagingURL }
    /// 若整文件已完整下载并成功原子提交给当前账号缓存，返回最终缓存文件路径；否则为 nil。
    var committedCacheURL: URL? { loader.committedCacheURL }

    init(
        media: LessonMedia,
        client: APIClient,
        cacheStore: any LessonAudioCacheStoring,
        stagingDirectory: URL? = nil,
        rangeFallbackThreshold: Int64 = LessonStreamingMediaLoader.defaultRangeFallbackThreshold
    ) {
        let loader = LessonStreamingMediaLoader(
            media: media,
            client: client,
            cacheStore: cacheStore,
            stagingDirectory: stagingDirectory,
            rangeFallbackThreshold: rangeFallbackThreshold
        )
        self.loader = loader
        let ext = DiskLessonAudioCacheStore.fileExtension(for: media.contentType)
        let customURL = Self.makeCustomAssetURL(mediaId: media.id, fileExtension: ext)
        let asset = AVURLAsset(url: customURL)
        // 必须在创建 AVPlayerItem 或调用 asset.load(...) 之前挂好代理，所有资源加载才会路由到自定义加载器。
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        self.asset = asset
    }

    /// 幂等启动后台顺序流下载，使首包下载与 `AVURLAsset` 初始化并行推进。
    func start() {
        loader.start()
    }

    /// 取消未完成网络任务并清理未提交缓存的 `.part` 文件；已原子移交缓存层的文件保持完好。
    func cancel() {
        loader.cancel()
    }

    /// 生成不含任何凭据的内部自定义 scheme URL，仅用于把 `AVURLAsset` 绑定到 `AVAssetResourceLoaderDelegate`。
    static func makeCustomAssetURL(mediaId: String, fileExtension: String) -> URL {
        var components = URLComponents()
        components.scheme = LessonStreamingMediaLoader.customScheme
        components.host = "lesson-media"
        components.path = "/\(mediaId).\(fileExtension)"
        // 兜底 URL 同样保持自定义 scheme 且不含 token。
        return components.url ?? URL(string: "\(LessonStreamingMediaLoader.customScheme)://lesson-media/\(mediaId).audio")!
    }

    deinit {
        loader.cancel()
    }
}

/// 基于公开 `AVAssetResourceLoaderDelegate` 的渐进流式加载器：
/// 1. 发起 1 条带 Bearer 鉴权的 `GET /api/v1/media/{id}/content` 顺序写入本地 `.part` staging 文件；
/// 2. 收到首段字节后立即填充 `contentInformationRequest` 并把字节吐给 `AVPlayer`，不等整文件下完即可就绪；
/// 3. 若播放器请求远超当前下载进度的字节偏移（例如跳播后半段或非 faststart M4A 读文件尾 `moov`），
///    自动通过 `APIClient.fetchMediaRange` 发单段 `Range: bytes=start-end`（支持 206 及 200 降级）兜底；
/// 4. 主流完整收完并校验长度后，原子提交到当前账号隔离缓存目录，零重复下载流量。
final class LessonStreamingMediaLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    static let customScheme = "elmedia"
    /// 超过已下载位置 128 KiB 的跳跃请求立即触发按需 206 Range 兜底，避免阻塞等待顺序流追上。
    static let defaultRangeFallbackThreshold: Int64 = 128 * 1_024
    /// 单次喂给 `AVAssetResourceLoadingDataRequest` 的切片上限，控制单次读取内存峰值。
    private static let readSliceSize = 64 * 1_024
    /// 单次按需 Range 兜底的最大字节窗口（512 KiB），避免 `requestsAllDataToEndOfResource` 时一次性缓冲过大。
    private static let maxRangeChunkBytes: Int64 = 512 * 1_024

    /// 专用串行队列：作为 `AVAssetResourceLoader` 的代理队列，也保护全部可变状态，避免锁竞争与死锁。
    let queue: DispatchQueue
    /// 本次流式会话独占的 staging 临时文件路径（`<UUID>.part`），防止同账号并发下载互相写脏。
    let stagingURL: URL

    private let media: LessonMedia
    private let client: APIClient
    private let cacheStore: any LessonAudioCacheStoring
    private let stagingDirectory: URL
    private let rangeFallbackThreshold: Int64

    // 以下可变状态全部严格限定在 `queue` 上访问。
    private var activeFileURL: URL
    private var committedURL: URL?
    private var writeHandle: FileHandle?
    private var knownContentLength: Int64?
    private var knownContentType: String?
    private var downloadedLength: Int64 = 0
    private var isStreamStarted = false
    private var isStreamFinished = false
    private var isCancelled = false
    private var streamError: Error?
    private var streamTask: Task<Void, Never>?
    private var pendingRequests: [AVAssetResourceLoadingRequest] = []
    private var rangeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var completionWaiters: [CheckedContinuation<URL?, Never>] = []

    /// 线程安全读取已提交的缓存 URL（若尚未完成提交或使用 NoOp 缓存则返回 nil）。
    var committedCacheURL: URL? {
        queue.sync { committedURL }
    }

    init(
        media: LessonMedia,
        client: APIClient,
        cacheStore: any LessonAudioCacheStoring,
        stagingDirectory: URL? = nil,
        rangeFallbackThreshold: Int64 = LessonStreamingMediaLoader.defaultRangeFallbackThreshold
    ) {
        self.media = media
        self.client = client
        self.cacheStore = cacheStore
        self.rangeFallbackThreshold = max(0, rangeFallbackThreshold)
        self.queue = DispatchQueue(label: "com.englishlearning.lesson-streaming-loader.\(UUID().uuidString)")
        let stagingDir = stagingDirectory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("LessonAudioStaging", isDirectory: true)
        self.stagingDirectory = stagingDir
        let fileURL = stagingDir.appendingPathComponent("\(UUID().uuidString).part")
        self.stagingURL = fileURL
        self.activeFileURL = fileURL
        // 优先采纳 `/lessons/{id}/media` 已返回的 sizeBytes 与 contentType，
        // 使首包到达前就能准确识别总长与 UTI，无需等整文件结束。
        if let size = media.sizeBytes, size > 0 {
            self.knownContentLength = size
        }
        self.knownContentType = DiskLessonAudioCacheStore.normalizedMIME(media.contentType)
        super.init()
    }

    /// 幂等启动主顺序流下载。
    func start() {
        queue.async {
            self.startLocked()
        }
    }

    /// 取消主流与全部在途 Range 请求，结束挂起的加载请求，并清理未提交缓存的 `.part` 临时文件。
    func cancel() {
        queue.async {
            self.cancelLocked()
        }
    }

    /// 等待主顺序流结束（成功提交缓存、失败或取消）；主要用于单元测试确定性断言落盘结果，不依赖脆弱 sleep。
    func waitForStreamFinish() async -> URL? {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.isStreamFinished || self.isCancelled || self.streamError != nil {
                    continuation.resume(returning: self.committedURL)
                } else {
                    self.completionWaiters.append(continuation)
                }
            }
        }
    }

    /// 排空内部串行队列（供单元测试在 `reset()` / `cancel()` 后确定性验证临时文件已被删除）。
    func flushQueue() async {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume()
            }
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        // 仅接管自定义 scheme，拒绝任何非预期地址。
        guard loadingRequest.request.url?.scheme?.lowercased() == Self.customScheme else {
            return false
        }
        if isCancelled {
            loadingRequest.finishLoading(with: CancellationError())
            return true
        }
        if let error = streamError {
            loadingRequest.finishLoading(with: error)
            return true
        }
        if !isStreamStarted {
            startLocked()
        }
        pendingRequests.append(loadingRequest)
        drainPendingRequestsLocked()
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        pendingRequests.removeAll { $0 === loadingRequest }
        let key = ObjectIdentifier(loadingRequest)
        if let task = rangeTasks.removeValue(forKey: key) {
            task.cancel()
        }
    }

    // MARK: - 主顺序流生命周期（全部在 `queue` 内执行）

    private func startLocked() {
        guard !isStreamStarted, !isCancelled else { return }
        isStreamStarted = true
        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: stagingURL.path, contents: nil) else {
                throw APIError.invalidResponse
            }
            writeHandle = try FileHandle(forWritingTo: stagingURL)
        } catch {
            handleStreamFailedLocked(error)
            return
        }

        let mediaId = media.id
        let apiClient = client
        streamTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await apiClient.streamMedia(
                    path: "api/v1/media/\(mediaId)/content",
                    onHeaders: { [weak self] headers in
                        try self?.handleStreamHeaders(headers)
                    },
                    onChunk: { [weak self] chunk in
                        try self?.handleStreamChunk(chunk)
                    }
                )
                self?.queue.async {
                    self?.handleStreamCompletedLocked()
                }
            } catch {
                self?.queue.async {
                    self?.handleStreamFailedLocked(error)
                }
            }
        }
    }

    /// 收到 HTTP 响应头后同步更新元数据并唤醒挂起的加载请求，保证严格早于第一块数据。
    private func handleStreamHeaders(_ headers: MediaStreamHeaders) throws {
        try queue.sync {
            if isCancelled { throw CancellationError() }
            if let mime = headers.contentType, !mime.isEmpty {
                knownContentType = mime
            }
            if let length = headers.contentLength, length > 0 {
                knownContentLength = length
            }
            drainPendingRequestsLocked()
        }
    }

    /// 每收到一块音频字节立刻顺序写入 staging 文件并推给 `AVPlayer`，实现边下边播。
    private func handleStreamChunk(_ chunk: Data) throws {
        try queue.sync {
            if isCancelled { throw CancellationError() }
            guard let handle = writeHandle else { throw APIError.invalidResponse }
            try handle.write(contentsOf: chunk)
            downloadedLength += Int64(chunk.count)
            drainPendingRequestsLocked()
        }
    }

    private func handleStreamCompletedLocked() {
        try? writeHandle?.close()
        writeHandle = nil
        streamTask = nil
        guard !isCancelled else { return }

        guard downloadedLength > 0 else {
            handleStreamFailedLocked(APIError.invalidResponse)
            return
        }
        if knownContentLength == nil {
            knownContentLength = downloadedLength
        }
        // 若已知服务端总字节数，必须严格核对实际收到的字节数，防止中途断流把残缺文件提交为缓存。
        if let expected = knownContentLength, expected > 0, downloadedLength != expected {
            handleStreamFailedLocked(APIError.invalidResponse)
            return
        }

        isStreamFinished = true
        // 完整下载后原子提交到当前账号隔离缓存目录；若当前是 NoOp 缓存或磁盘空间不足，
        // 则保留 staging 文件供本次播放继续使用，并在播放器 reset/deinit 时自动删除。
        if let cachedURL = try? cacheStore.commitCompletedFile(
            from: stagingURL,
            mediaId: media.id,
            expectedSize: knownContentLength,
            contentType: knownContentType
        ) {
            activeFileURL = cachedURL
            committedURL = cachedURL
        }

        drainPendingRequestsLocked()
        notifyCompletionWaitersLocked()
    }

    private func handleStreamFailedLocked(_ error: Error) {
        try? writeHandle?.close()
        writeHandle = nil
        streamTask = nil
        guard !isCancelled else {
            notifyCompletionWaitersLocked()
            return
        }
        streamError = error
        // 未提交缓存的临时 staging 文件在失败时立即删除，避免残留孤儿 `.part` 文件。
        if committedURL == nil {
            try? FileManager.default.removeItem(at: stagingURL)
        }
        for (_, task) in rangeTasks { task.cancel() }
        rangeTasks.removeAll()
        let toFail = pendingRequests
        pendingRequests.removeAll()
        for request in toFail where !request.isCancelled && !request.isFinished {
            request.finishLoading(with: error)
        }
        notifyCompletionWaitersLocked()
    }

    private func cancelLocked() {
        guard !isCancelled else { return }
        isCancelled = true
        streamTask?.cancel()
        streamTask = nil
        for (_, task) in rangeTasks { task.cancel() }
        rangeTasks.removeAll()
        try? writeHandle?.close()
        writeHandle = nil

        let toFinish = pendingRequests
        pendingRequests.removeAll()
        for request in toFinish where !request.isCancelled && !request.isFinished {
            request.finishLoading(with: CancellationError())
        }

        // 所有权守卫：只有尚未移交给缓存层的 `.part` 临时文件才允许删除，绝不删除已提交的缓存文件。
        if committedURL == nil {
            try? FileManager.default.removeItem(at: stagingURL)
        }
        notifyCompletionWaitersLocked()
    }

    private func notifyCompletionWaitersLocked() {
        let waiters = completionWaiters
        completionWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: committedURL)
        }
    }

    // MARK: - 响应 AVAssetResourceLoadingRequest 与按需 206 Range 兜底

    private func drainPendingRequestsLocked() {
        guard !pendingRequests.isEmpty else { return }
        var remaining: [AVAssetResourceLoadingRequest] = []

        for request in pendingRequests {
            let key = ObjectIdentifier(request)
            if request.isCancelled || request.isFinished {
                rangeTasks.removeValue(forKey: key)?.cancel()
                continue
            }
            if let error = streamError {
                rangeTasks.removeValue(forKey: key)?.cancel()
                request.finishLoading(with: error)
                continue
            }

            // 1. 优先填充内容信息（UTI + 总长度 + 支持 Range）。
            // Apple AVAssetResourceLoader 要求：包含 contentInformationRequest 的请求必须在填完
            // contentType / contentLength 之后才能喂数据并 finishLoading()；
            // 若服务端既未提供 sizeBytes 也未提供 Content-Length，需暂存等待 EOF 明确总长，绝不能提前结束请求。
            if let info = request.contentInformationRequest {
                guard let totalLength = knownContentLength else {
                    remaining.append(request)
                    continue
                }
                info.contentType = Self.utiIdentifier(for: knownContentType)
                info.contentLength = totalLength
                info.isByteRangeAccessSupported = true
            }

            // 2. 仅请求元信息、无数据区间的请求：填完内容信息后立刻完成。
            guard let dataRequest = request.dataRequest else {
                request.finishLoading()
                continue
            }

            // 3. 若该请求已派发按需 Range 兜底任务，等待其返回即可。
            if rangeTasks[key] != nil {
                remaining.append(request)
                continue
            }

            let currentOffset = dataRequest.currentOffset
            if let totalLength = knownContentLength, currentOffset >= totalLength {
                request.finishLoading()
                continue
            }

            let targetEnd: Int64?
            if dataRequest.requestsAllDataToEndOfResource {
                targetEnd = knownContentLength
            } else {
                let rawEnd = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
                targetEnd = knownContentLength.map { min(rawEnd, $0) } ?? rawEnd
            }

            // 4. 请求位置落在已下载前缀内：直接从本地 staging / 缓存文件分片吐出字节。
            if currentOffset < downloadedLength {
                let availableEnd = targetEnd.map { min($0, downloadedLength) } ?? downloadedLength
                do {
                    try feedBytesFromActiveFileLocked(
                        to: dataRequest,
                        from: currentOffset,
                        upTo: availableEnd
                    )
                } catch {
                    request.finishLoading(with: error)
                    continue
                }

                let updatedOffset = dataRequest.currentOffset
                if let end = targetEnd, updatedOffset >= end {
                    request.finishLoading()
                    continue
                }
                if isStreamFinished {
                    request.finishLoading()
                    continue
                }
                remaining.append(request)
                continue
            }

            // 5. 请求位置超出已下载前缀：若流已结束直接收尾；否则按阈值决定等待顺序流或发按需 206 Range。
            if isStreamFinished {
                request.finishLoading()
                continue
            }

            if let totalLength = knownContentLength,
               currentOffset > downloadedLength + rangeFallbackThreshold {
                let desiredEnd = targetEnd ?? totalLength
                startRangeFallbackLocked(
                    for: request,
                    start: currentOffset,
                    desiredEnd: desiredEnd,
                    totalLength: totalLength
                )
            }
            remaining.append(request)
        }

        pendingRequests = remaining
    }

    /// 从当前活跃文件（未提交时为 `.part` staging，提交后为缓存文件）以只读句柄按块读取字节并喂给播放器。
    private func feedBytesFromActiveFileLocked(
        to dataRequest: AVAssetResourceLoadingDataRequest,
        from startOffset: Int64,
        upTo endOffset: Int64
    ) throws {
        guard endOffset > startOffset else { return }
        let handle = try FileHandle(forReadingFrom: activeFileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(startOffset))

        var cursor = startOffset
        while cursor < endOffset {
            let remaining = Int(min(Int64(Self.readSliceSize), endOffset - cursor))
            guard let slice = try handle.read(upToCount: remaining), !slice.isEmpty else {
                break
            }
            dataRequest.respond(with: slice)
            cursor += Int64(slice.count)
        }
    }

    /// 当播放器需要文件后半段（如恢复历史进度或读取 M4A 尾部 `moov` atom）时，
    /// 直接通过 `APIClient.fetchMediaRange` 发起单段 `Range: bytes=start-end` 兜底，不阻塞等待整文件下完。
    private func startRangeFallbackLocked(
        for request: AVAssetResourceLoadingRequest,
        start: Int64,
        desiredEnd: Int64,
        totalLength: Int64
    ) {
        let key = ObjectIdentifier(request)
        guard rangeTasks[key] == nil else { return }

        let cappedEnd = min(desiredEnd - 1, start + Self.maxRangeChunkBytes - 1)
        let finalEnd = min(cappedEnd, totalLength - 1)
        guard finalEnd >= start else {
            request.finishLoading()
            return
        }

        let mediaId = media.id
        let apiClient = client
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let response = try await apiClient.fetchMediaRange(
                    path: "api/v1/media/\(mediaId)/content",
                    start: start,
                    end: finalEnd
                )
                self?.queue.async {
                    self?.handleRangeResponseLocked(
                        for: request,
                        response: response,
                        requestedStart: start,
                        requestedEnd: finalEnd
                    )
                }
            } catch {
                self?.queue.async {
                    self?.handleRangeFailureLocked(for: request, error: error)
                }
            }
        }
        rangeTasks[key] = task
    }

    private func handleRangeResponseLocked(
        for request: AVAssetResourceLoadingRequest,
        response: MediaRangeResponse,
        requestedStart: Int64,
        requestedEnd: Int64
    ) {
        let key = ObjectIdentifier(request)
        rangeTasks.removeValue(forKey: key)
        guard !isCancelled, !request.isCancelled, !request.isFinished,
              let dataRequest = request.dataRequest else {
            pendingRequests.removeAll { $0 === request }
            return
        }

        if knownContentLength == nil, let total = response.totalLength, total > 0 {
            knownContentLength = total
        }
        if let mime = response.contentType, !mime.isEmpty, knownContentType == nil {
            knownContentType = mime
        }
        if let info = request.contentInformationRequest, let totalLength = knownContentLength {
            info.contentType = Self.utiIdentifier(for: knownContentType)
            info.contentLength = totalLength
            info.isByteRangeAccessSupported = true
        }

        let expectedCount = Int(requestedEnd - requestedStart + 1)
        let payload: Data
        if response.statusCode == 206 {
            // 后端正常返回 206 Partial Content：直接使用返回区间数据（必要时按请求长度裁剪）。
            payload = Data(response.data.prefix(expectedCount))
        } else {
            // 兼容服务端降级返回 200 整文件：从完整正文中精准截取目标字节区间喂给播放器。
            let lower = Int(requestedStart)
            let upper = min(response.data.count, Int(requestedEnd) + 1)
            payload = lower < upper ? response.data.subdata(in: lower..<upper) : Data()
        }

        if !payload.isEmpty {
            dataRequest.respond(with: payload)
        } else {
            request.finishLoading(with: APIError.invalidResponse)
            pendingRequests.removeAll { $0 === request }
            return
        }

        // 检查本次请求是否已全部满足；未满足（例如超出单次 512 KiB 窗口）则继续调度下一段。
        let updatedOffset = dataRequest.currentOffset
        let isSatisfied: Bool
        if dataRequest.requestsAllDataToEndOfResource {
            isSatisfied = knownContentLength.map { updatedOffset >= $0 } ?? false
        } else {
            let rawEnd = dataRequest.requestedOffset + Int64(dataRequest.requestedLength)
            let boundedEnd = knownContentLength.map { min(rawEnd, $0) } ?? rawEnd
            isSatisfied = updatedOffset >= boundedEnd
        }

        if isSatisfied {
            request.finishLoading()
            pendingRequests.removeAll { $0 === request }
        } else {
            drainPendingRequestsLocked()
        }
    }

    private func handleRangeFailureLocked(for request: AVAssetResourceLoadingRequest, error: Error) {
        let key = ObjectIdentifier(request)
        rangeTasks.removeValue(forKey: key)
        pendingRequests.removeAll { $0 === request }
        guard !isCancelled, !request.isCancelled, !request.isFinished else { return }
        request.finishLoading(with: error)
    }

    /// 将 HTTP MIME 类型映射为 Apple `AVAssetResourceLoadingContentInformationRequest` 要求的 UTI 标识符。
    static func utiIdentifier(for mimeType: String?) -> String {
        let normalized = DiskLessonAudioCacheStore.normalizedMIME(mimeType)
        if let mime = normalized, let utType = UTType(mimeType: mime) {
            return utType.identifier
        }
        switch normalized {
        case "audio/mp3", "audio/mpeg":
            return UTType.mp3.identifier
        case "audio/m4a", "audio/x-m4a", "audio/mp4":
            return UTType.mpeg4Audio.identifier
        case "audio/wav", "audio/x-wav", "audio/wave":
            return UTType.wav.identifier
        case "audio/aac":
            return "public.aac-audio"
        default:
            return UTType.audio.identifier
        }
    }
}

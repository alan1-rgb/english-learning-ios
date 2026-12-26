import AVFoundation
import Combine
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import EnglishLearning

/// 确定性验证课文音频流式边下边播、206 Range 兜底与 200 降级、鉴权与 401/会话切换取消、
/// 完成后原子写穿到 O1/O2 `OfflineCacheStore`（带播放期 pin 保护与 `clearGeneration` 防回写），
/// 以及二次打开（含听写）零网络命中和全部 `LessonAudioSource` 所有权清理规则。
@MainActor
final class LessonAudioStreamingTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("LessonAudioStreamingTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot = tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    /// 验证流式请求携带 Bearer、URL 不含 token、收到 401 发布 `.apiUnauthorized`，且切换会话代次立即取消。
    func testStreamingCarriesBearerReports401AndCancelsOnSessionChange() async throws {
        let unauthorizedPosted = expectation(description: "401 响应必须发布 apiUnauthorized 通知")
        let center = NotificationCenter()
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: .main) { notification in
            let info = notification.object as? UnauthorizedRequest
            XCTAssertEqual(info?.authorization, "Bearer streaming-secret-token")
            unauthorizedPosted.fulfill()
        }
        defer { center.removeObserver(observer) }

        let harness401 = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/media/99/content")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer streaming-secret-token")
            XCTAssertNil(request.url?.query, "token 不得出现在请求 URL 中")
            return MockHTTPResponse(statusCode: 401)
        }
        defer { withExtendedLifetime(harness401) {} }

        let client401 = makeClient(harness: harness401, token: "streaming-secret-token", center: center)
        let media = LessonMedia(id: "99", lessonId: "10", originalName: "lesson.wav", contentType: "audio/wav", sizeBytes: 4096)
        let stagingDir = tempRoot.appendingPathComponent("staging-401", isDirectory: true)
        let handle = LessonStreamingAudioHandle(
            media: media, client: client401, commitToCache: nil, stagingDirectory: stagingDir
        )
        XCTAssertEqual(handle.asset.url.scheme, LessonStreamingMediaLoader.customScheme)
        XCTAssertNil(handle.asset.url.query, "AVURLAsset 自定义 URL 不得包含 token")

        let player = LessonAudioPlayer()
        defer { player.reset() }
        do {
            try await player.prepare(source: .streaming(handle), positionMs: 0)
            XCTFail("401 响应不应进入正常播放准备")
        } catch {
            // 预期抛出错误（AVFoundation 或 APIError）。
        }
        await fulfillment(of: [unauthorizedPosted], timeout: 2)
        await handle.loader.flushQueue()
        XCTAssertFalse(FileManager.default.fileExists(atPath: handle.stagingURL.path), "401 失败后必须清理 .part 文件")

        // 验证切换登录代次后，旧会话客户端发起的流式请求立刻被取消且不访问网络。
        let context = SessionContext()
        let harnessSession = try NetworkTestHarness { _ in
            XCTFail("切换会话后旧客户端不得再发送媒体请求")
            return MockHTTPResponse(statusCode: 200)
        }
        defer { withExtendedLifetime(harnessSession) {} }
        let scopedClient = makeClient(harness: harnessSession, token: "old-token", context: context).scopedToCurrentSession()
        context.advance()
        do {
            try await scopedClient.streamMedia(
                path: "api/v1/media/99/content",
                onHeaders: { _ in },
                onChunk: { _ in }
            )
            XCTFail("会话切换后必须抛出 CancellationError")
        } catch is CancellationError {
            XCTAssertTrue(harnessSession.requests.isEmpty)
        }
    }

    /// 模拟慢速流：主连接仅发首块（128 KiB）后挂起不结束，验证在整文件未下完前播放器即可进入 isReady == true，
    /// 且 0ms 初始就绪跳过冗余零容差 seek；中途 reset 彻底清理 .part staging 且绝不污染 O1 `OfflineCacheStore`。
    func testStreamingBecomesReadyBeforeWholeFileCompletesAndCleansStagingOnReset() async throws {
        let wavData = try makeSilentWAVData(seconds: 4)
        let mimeType = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let firstChunkSize = 128 * 1_024
        XCTAssertGreaterThan(wavData.count, firstChunkSize * 2, "测试音频必须明显大于首块，确保整文件远未下完")

        let mainStreamCancelled = expectation(description: "播放器 reset 后挂起的主流连接被取消")
        let lock = NSLock()
        var mainStreamRequests = 0

        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/99/content")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer streaming-test-token")
            if let rangeHeader = request.value(forHTTPHeaderField: "Range") {
                return Self.makeRange206Response(for: rangeHeader, fullData: wavData, mimeType: mimeType)
            }
            lock.lock()
            mainStreamRequests += 1
            lock.unlock()
            // 仅下发前 128 KiB 后保持连接打开（模拟剩余数百 KiB 仍在传输中）。
            return MockHTTPResponse(
                statusCode: 200,
                headers: [
                    "Content-Type": mimeType,
                    "Content-Length": "\(wavData.count)",
                    "Accept-Ranges": "bytes"
                ],
                chunks: [wavData.prefix(firstChunkSize)],
                keepsConnectionOpen: true,
                onStop: { mainStreamCancelled.fulfill() }
            )
        }
        defer { withExtendedLifetime(harness) {} }

        let offlineStore = try makeBoundOfflineStore(username: "alice", token: "streaming-test-token")
        let service = LessonsService(
            client: makeClient(harness: harness, token: "streaming-test-token"),
            offlineCache: offlineStore
        )
        let stagingDir = tempRoot.appendingPathComponent("staging-partial", isDirectory: true)
        let media = LessonMedia(
            id: "99", lessonId: "10", originalName: "lesson.wav",
            contentType: mimeType, sizeBytes: Int64(wavData.count)
        )
        let source = try await service.prepareLessonAudioSource(
            for: media,
            lessonId: "10",
            lessonTitle: "Partial Stream",
            contentVersion: 1,
            stagingDirectory: stagingDir
        )
        guard case .streaming(let handle) = source else {
            return XCTFail("未命中缓存时应返回 .streaming 边下边播句柄")
        }

        let player = LessonAudioPlayer()
        defer { player.reset() }

        let ready = expectation(description: "整文件未下完前播放器即可进入就绪状态")
        let readyObs = player.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
        defer { readyObs.cancel() }

        try await player.prepare(source: .streaming(handle), positionMs: 0)
        // 整文件尚未下完，waitForCacheCommitIfFullyDownloaded() 必须零阻塞立即返回。
        await handle.waitForCacheCommitIfFullyDownloaded()
        await fulfillment(of: [ready], timeout: 5)

        XCTAssertTrue(player.isReady)
        XCTAssertEqual(Double(player.durationMs), 4_000, accuracy: 50)
        XCTAssertEqual(player.initialZeroSeekSkippedCount, 1, "0ms 初始就绪应跳过零容差 seek")
        XCTAssertNil(handle.committedCacheURL, "整文件尚未下完，绝不能提前写入 O1 缓存目录")
        XCTAssertEqual(player.currentFileOwnership, .ownedTemporary)
        let partialCached = await offlineStore.audioFileURL(lessonId: "10", generation: offlineStore.generation)
        XCTAssertNil(partialCached)

        lock.lock()
        let count = mainStreamRequests
        lock.unlock()
        XCTAssertEqual(count, 1)

        // 中途 reset：取消挂起连接、清理 .part 文件且不提交 O1 缓存。
        player.reset()
        await fulfillment(of: [mainStreamCancelled], timeout: 2)
        await handle.loader.flushQueue()
        XCTAssertFalse(FileManager.default.fileExists(atPath: handle.stagingURL.path), "中途 reset 必须彻底清理 .part 临时文件")
        let cachedAfterReset = await offlineStore.audioFileURL(lessonId: "10", generation: offlineStore.generation)
        XCTAssertNil(cachedAfterReset)
        XCTAssertEqual(offlineStore.stats.entryCount, 0)
    }

    /// 验证按需 206 Range 兜底：
    /// 1. 超过已下载前缀偏移的请求准确发送单段 `Range: bytes=start-end` 并正确返回 206 字节；
    /// 2. 兼容服务端降级返回 200 整文件（精确切片满足请求，不报错）。
    func testOnDemandRangeFallbackSupports206And200Downgrade() async throws {
        let wavData = try makeSilentWAVData(seconds: 2)
        let mimeType = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let lock = NSLock()
        var observedRangeHeaders: [String] = []
        var force200Downgrade = false

        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer range-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "If-Range"), "不发送 If-Range，避免触发后端强制 200 降级")
            if let rangeHeader = request.value(forHTTPHeaderField: "Range") {
                lock.lock()
                observedRangeHeaders.append(rangeHeader)
                let downgrade = force200Downgrade
                lock.unlock()
                if downgrade {
                    return MockHTTPResponse(
                        statusCode: 200,
                        headers: ["Content-Type": mimeType, "Content-Length": "\(wavData.count)"],
                        chunks: [wavData]
                    )
                }
                return Self.makeRange206Response(for: rangeHeader, fullData: wavData, mimeType: mimeType)
            }
            // 主顺序流仅发前 8 KiB 后挂起，使跳到音频后半段时必定触发按需 Range 兜底。
            return MockHTTPResponse(
                statusCode: 200,
                headers: [
                    "Content-Type": mimeType,
                    "Content-Length": "\(wavData.count)",
                    "Accept-Ranges": "bytes"
                ],
                chunks: [wavData.prefix(8 * 1_024)],
                keepsConnectionOpen: true
            )
        }
        defer { withExtendedLifetime(harness) {} }

        let client = makeClient(harness: harness, token: "range-token")

        // 1. 直接验证 APIClient.fetchMediaRange 的 206 解析与 200 降级。
        let slice206 = try await client.fetchMediaRange(path: "api/v1/media/99/content", start: 20_000, end: 24_095)
        XCTAssertEqual(slice206.statusCode, 206)
        XCTAssertEqual(slice206.totalLength, Int64(wavData.count))
        XCTAssertEqual(slice206.data, wavData.subdata(in: 20_000..<24_096))

        lock.lock()
        force200Downgrade = true
        lock.unlock()
        let slice200 = try await client.fetchMediaRange(path: "api/v1/media/99/content", start: 20_000, end: 24_095)
        XCTAssertEqual(slice200.statusCode, 200)
        XCTAssertEqual(slice200.totalLength, Int64(wavData.count))
        XCTAssertEqual(slice200.data.count, wavData.count)

        // 2. 在完整 AVPlayer 流式场景下：主顺序流只停在 8 KiB，设定 4 KiB 阈值并直接 seek 到 1_500ms（约 264 KiB 处），
        // 验证加载器通过按需 Range（先测 206，再测 200 降级）顺利完成定位与就绪。
        for downgradeMode in [false, true] {
            lock.lock()
            force200Downgrade = downgradeMode
            observedRangeHeaders.removeAll()
            lock.unlock()

            let media = LessonMedia(
                id: "99", lessonId: "10", originalName: "lesson.wav",
                contentType: mimeType, sizeBytes: Int64(wavData.count)
            )
            let handle = LessonStreamingAudioHandle(
                media: media,
                client: client,
                commitToCache: nil,
                stagingDirectory: tempRoot.appendingPathComponent("staging-range-\(downgradeMode)", isDirectory: true),
                rangeFallbackThreshold: 4 * 1_024
            )
            let player = LessonAudioPlayer()
            defer { player.reset() }

            let ready = expectation(description: "按需 Range（降级=\(downgradeMode)）完成音频后半段定位")
            let obs = player.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
            defer { obs.cancel() }

            try await player.prepare(source: .streaming(handle), positionMs: 1_500)
            await fulfillment(of: [ready], timeout: 20)
            XCTAssertTrue(player.isReady)
            XCTAssertEqual(Double(player.positionMs), 1_500, accuracy: 25)

            lock.lock()
            let headers = observedRangeHeaders
            lock.unlock()
            XCTAssertFalse(headers.isEmpty, "跳到远超已下载前缀的 1500ms 必须触发按需单段 Range 请求")
            XCTAssertTrue(headers.allSatisfy { $0.hasPrefix("bytes=") && !$0.contains(",") }, "只能发送单段 Range 头")
        }
    }

    /// 验证完整流式传输后原子写穿到 O1 `OfflineCacheStore`（单一真相源 + 播放期 pin 保护），
    /// 随后课文重开与切入听写均零 `/content` 网络请求，且缓存绝不被 reset 误删、离页后 pin 归零。
    func testCompletedStreamCommitsToOfflineCacheAndSecondOpenPlusDictationUseZeroContentRequests() async throws {
        let wavData = try makeSilentWAVData(seconds: 2)
        let mimeType = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let lessonJSON = """
        {"id":"10","courseId":"7","title":"Stream Cache","version":1,"sentences":[
          {"text":"Hello.","translation":"你好。","startMs":0,"endMs":800},
          {"text":"World.","translation":"世界。","startMs":800,"endMs":1600}
        ],"progress":null}
        """
        let mediaJSON = """
        {"id":"99","lessonId":"10","originalName":"lesson.wav","contentType":"\(mimeType)","sizeBytes":\(wavData.count),"sha256":"abc123"}
        """
        let lock = NSLock()
        var contentRequestCount = 0

        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(lessonJSON.utf8)])
            case "/api/v1/lessons/10/media":
                return MockHTTPResponse(chunks: [Data(mediaJSON.utf8)])
            case "/api/v1/media/99/content":
                lock.lock()
                contentRequestCount += 1
                lock.unlock()
                // 分 4 块顺序到达，模拟真实流式传输完成后原子写穿 O1。
                let chunkSize = max(1, wavData.count / 4)
                var chunks: [Data] = []
                var offset = 0
                while offset < wavData.count {
                    let end = min(wavData.count, offset + chunkSize)
                    chunks.append(wavData.subdata(in: offset..<end))
                    offset = end
                }
                return MockHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": mimeType, "Content-Length": "\(wavData.count)", "Accept-Ranges": "bytes"],
                    chunks: chunks
                )
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        defer { withExtendedLifetime(harness) {} }

        let offlineStore = try makeBoundOfflineStore(username: "alice", token: "cache-token")
        let mediaKey = OfflineCacheStore.lessonMediaKey(lessonId: "10")
        let service = LessonsService(
            client: makeClient(harness: harness, token: "cache-token"),
            offlineCache: offlineStore
        )

        // 1. 首次进入课文：流式加载并原子写穿进 O1 `OfflineCacheStore`，同时持有播放期 pin 租约。
        let firstModel = LessonModel(lessonId: "10", service: service)
        let firstReady = expectation(description: "首次进入课文音频就绪")
        let obs1 = firstModel.audio.$isReady.filter { $0 }.prefix(1).sink { _ in firstReady.fulfill() }
        await firstModel.activate()
        await fulfillment(of: [firstReady], timeout: 5)
        obs1.cancel()

        let cachedURLValue = await offlineStore.audioFileURL(lessonId: "10", generation: offlineStore.generation)
        let cachedURL = try XCTUnwrap(cachedURLValue, "流式完整接收后必须落盘到 O1 OfflineCacheStore")
        XCTAssertEqual(try Data(contentsOf: cachedURL), wavData)
        XCTAssertEqual(firstModel.audio.currentFileOwnership, .borrowedCached)
        XCTAssertEqual(offlineStore.activePinCount(forKey: mediaKey), 1)
        lock.lock()
        let afterFirstOpen = contentRequestCount
        lock.unlock()
        XCTAssertEqual(afterFirstOpen, 1)

        // 2. 退出课文触发 audio.reset()：缓存文件必须保留，播放期 pin 租约同步归零。
        let lessonDetail = try XCTUnwrap(firstModel.lesson)
        firstModel.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path), "课文页 deactivate() 绝不能删除 O1 离线音频缓存")
        XCTAssertEqual(offlineStore.activePinCount(forKey: mediaKey), 0)

        // 3. 切入听写页：命中同一份 O1 缓存，/content 请求数严格为 0（累计仍为 1）。
        let dictation = DictationPlaybackModel(lesson: lessonDetail, service: service)
        let dictationReady = expectation(description: "听写命中缓存就绪")
        let obs2 = dictation.audio.$isReady.filter { $0 }.prefix(1).sink { _ in dictationReady.fulfill() }
        await dictation.load()
        await fulfillment(of: [dictationReady], timeout: 5)
        obs2.cancel()
        XCTAssertTrue(dictation.hasLoaded)
        XCTAssertTrue(dictation.audio.isReady)
        XCTAssertEqual(dictation.audio.currentFileOwnership, .borrowedCached)
        XCTAssertEqual(offlineStore.activePinCount(forKey: mediaKey), 1)
        lock.lock()
        let afterDictation = contentRequestCount
        lock.unlock()
        XCTAssertEqual(afterDictation, 1, "从课文切入听写命中缓存后，/content 请求数必须为 0")

        dictation.deactivate()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path), "听写页 deactivate() 同样不能删除 O1 离线音频缓存")
        XCTAssertEqual(offlineStore.activePinCount(forKey: mediaKey), 0)

        // 4. 二次重新打开课文：再次命中 O1 缓存，/content 请求累计依然为 1。
        let secondModel = LessonModel(lessonId: "10", service: service)
        let secondReady = expectation(description: "二次进入课文命中缓存就绪")
        let obs3 = secondModel.audio.$isReady.filter { $0 }.prefix(1).sink { _ in secondReady.fulfill() }
        await secondModel.activate()
        await fulfillment(of: [secondReady], timeout: 5)
        obs3.cancel()
        XCTAssertEqual(secondModel.audio.currentFileOwnership, .borrowedCached)
        lock.lock()
        let afterSecondOpen = contentRequestCount
        lock.unlock()
        XCTAssertEqual(afterSecondOpen, 1, "二次打开课文命中缓存后，/content 请求数必须为 0")

        secondModel.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    /// 回归测试：流式传输在途期间用户执行「清空当前账号离线缓存」，
    /// 流式下载结束后必须被 `clearGeneration` 拦截绝不写回 O1 缓存，且 `reset()` 清理 `.part` 临时文件。
    func testStreamingInFlightClearCurrentAccountBlocksOfflineCacheWriteBack() async throws {
        let wavData = try makeSilentWAVData(seconds: 1)
        let mimeType = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let streamStarted = expectation(description: "流式音频 GET 请求已到达并挂起")

        final class ReleaseBox: @unchecked Sendable {
            private let lock = NSLock()
            private var deliver: (@Sendable () -> Void)?
            private var released = false

            func register(_ callback: @escaping @Sendable () -> Void) {
                lock.lock()
                if released {
                    lock.unlock()
                    callback()
                    return
                }
                deliver = callback
                lock.unlock()
            }

            func release() {
                lock.lock()
                released = true
                let callback = deliver
                deliver = nil
                lock.unlock()
                callback?()
            }
        }
        let releaseStream = ReleaseBox()

        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/99/content")
            streamStarted.fulfill()
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": mimeType, "Content-Length": "\(wavData.count)"],
                chunks: [wavData],
                onStartDefer: { deliver in
                    releaseStream.register(deliver)
                }
            )
        }
        defer {
            releaseStream.release()
            withExtendedLifetime(harness) {}
        }

        let offlineStore = try makeBoundOfflineStore(username: "alice", token: "clear-token")
        let service = LessonsService(
            client: makeClient(harness: harness, token: "clear-token"),
            offlineCache: offlineStore
        )
        let media = LessonMedia(
            id: "99", lessonId: "10", originalName: "lesson.wav",
            contentType: mimeType, sizeBytes: Int64(wavData.count)
        )
        let stagingDir = tempRoot.appendingPathComponent("staging-clear", isDirectory: true)
        let source = try await service.prepareLessonAudioSource(
            for: media,
            lessonId: "10",
            lessonTitle: "Clear Guard",
            contentVersion: 1,
            stagingDirectory: stagingDir
        )
        guard case .streaming(let handle) = source else {
            return XCTFail("未命中缓存时应返回 .streaming 句柄")
        }

        let player = LessonAudioPlayer()
        defer { player.reset() }
        let prepareTask = Task {
            try await player.prepare(source: .streaming(handle), positionMs: 0)
        }

        await fulfillment(of: [streamStarted], timeout: 2)
        // 在音频流尚未返回时清空当前账号缓存（递增 clearGeneration）。
        let cleared = await offlineStore.clearCurrentAccount()
        XCTAssertTrue(cleared)

        // 放行流式响应，等待播放准备和后台写穿尝试全部收尾。
        releaseStream.release()
        try await prepareTask.value
        let committedURL = await handle.loader.waitForStreamFinish()

        XCTAssertNil(committedURL, "清空前发起的在途流式下载绝不能写回已清空的 O1 缓存")
        XCTAssertEqual(player.currentFileOwnership, .ownedTemporary)
        await offlineStore.refresh()
        XCTAssertEqual(offlineStore.stats.entryCount, 0)
        XCTAssertEqual(offlineStore.stats.totalBytes, 0)

        // 播放器 reset 必须删除未被缓存层接管的 `.part` 临时文件。
        player.reset()
        await handle.loader.flushQueue()
        XCTAssertFalse(FileManager.default.fileExists(atPath: handle.stagingURL.path))
    }

    /// 验证 `.cachedFile` 与 `.preparedFile(.borrowedCached)` 在 `reset()` / 释放播放器后保持完好，
    /// 而 `.temporaryFile` 仍被删除（向后兼容）。
    func testAudioSourceOwnershipPreservesCachedFileAndDeletesTemporaryFile() async throws {
        let wavData = try makeSilentWAVData(seconds: 1)

        // 1. cachedFile：reset 与释放播放器后依然存在。
        let cachedURL = tempRoot.appendingPathComponent("owned-by-cache.wav")
        try wavData.write(to: cachedURL)
        do {
            let player = LessonAudioPlayer()
            try await player.prepare(source: .cachedFile(cachedURL), positionMs: 0)
            XCTAssertEqual(player.currentFileOwnership, .borrowedCached)
            player.reset()
        }
        // 等待后台删除队列排空一轮，确保即便错误派发了删除也能被观测到。
        await waitUtilityQueueBarrier()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path), "cachedFile 绝不能被播放器 reset 或 deinit 删除")

        // 2. temporaryFile（既有 prepare(fileURL:)）：reset 后仍会被删除。
        let tempURL = tempRoot.appendingPathComponent("owned-by-player.wav")
        try wavData.write(to: tempURL)
        let tempPlayer = LessonAudioPlayer()
        try await tempPlayer.prepare(fileURL: tempURL, positionMs: 0)
        XCTAssertEqual(tempPlayer.currentFileOwnership, .ownedTemporary)
        tempPlayer.reset()
        try await waitForFileRemoval(at: tempURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempURL.path), "temporaryFile 仍应由播放器清理，保持向后兼容")
    }

    /// 回归测试：当服务端既未提供 `sizeBytes` 也未返回 `Content-Length` 响应头，且响应分块传输时，
    /// 加载器必须等待 EOF 明确总长度并填完 `contentInformationRequest` 后再完成加载请求，
    /// 避免在 `knownContentLength == nil` 窗口提前结束 2 字节探测请求导致 CoreMedia 判解码失败。
    func testStreamingWithoutSizeBytesOrContentLengthWaitsForTotalLengthBeforeFinishingProbe() async throws {
        let wavData = try makeSilentWAVData(seconds: 2)
        let mimeType = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let harness = try NetworkTestHarness { _ in
            // 故意拆成 8 块且不附带 Content-Length，放大 chunk 到达与 EOF 之间的窗口。
            let step = max(1, wavData.count / 8)
            var chunks: [Data] = []
            var offset = 0
            while offset < wavData.count {
                let end = min(wavData.count, offset + step)
                chunks.append(wavData.subdata(in: offset..<end))
                offset = end
            }
            return MockHTTPResponse(
                statusCode: 200,
                headers: ["Content-Type": mimeType],
                chunks: chunks
            )
        }
        defer { withExtendedLifetime(harness) {} }

        let client = makeClient(harness: harness, token: "unknown-length-token")
        let media = LessonMedia(
            id: "99", lessonId: "10", originalName: "lesson.wav",
            contentType: mimeType, sizeBytes: nil
        )
        // 连续重复 5 轮，确保在无 Content-Length 场景下 100% 稳定就绪，不触发偶发解码失败。
        for round in 0..<5 {
            let handle = LessonStreamingAudioHandle(
                media: media,
                client: client,
                commitToCache: nil,
                stagingDirectory: tempRoot.appendingPathComponent("staging-unknown-\(round)", isDirectory: true)
            )
            let player = LessonAudioPlayer()
            defer { player.reset() }
            let ready = expectation(description: "第 \(round) 轮无 Content-Length 流式音频就绪")
            let obs = player.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
            defer { obs.cancel() }
            try await player.prepare(source: .streaming(handle), positionMs: 0)
            await fulfillment(of: [ready], timeout: 5)
            XCTAssertTrue(player.isReady)
            XCTAssertEqual(Double(player.durationMs), 2_000, accuracy: 50)
        }
    }

    // MARK: - 测试辅助方法

    private func makeBoundOfflineStore(username: String, token: String) throws -> OfflineCacheStore {
        let suite = "LessonAudioStreamingTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let root = tempRoot.appendingPathComponent("offline-\(UUID().uuidString)", isDirectory: true)
        let store = OfflineCacheStore(
            defaults: defaults,
            origin: "https://streaming-test.example.invalid",
            rootDirectory: root
        )
        store.activate(username: username, token: token)
        return store
    }

    private func makeClient(
        harness: NetworkTestHarness,
        token: String,
        center: NotificationCenter = NotificationCenter(),
        context: SessionContext = SessionContext()
    ) -> APIClient {
        APIClient(
            tokenStore: InMemoryTokenStore(token: token),
            session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: center,
            sessionContext: context
        )
    }

    private func makeSilentWAVData(seconds: Int) throws -> Data {
        let url = tempRoot.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let frameCount = AVAudioFrameCount(44_100 * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        try XCTUnwrap(buffer.floatChannelData?[0]).initialize(repeating: 0, count: Int(frameCount))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private static func makeRange206Response(for rangeHeader: String, fullData: Data, mimeType: String) -> MockHTTPResponse {
        let stripped = rangeHeader.replacingOccurrences(of: "bytes=", with: "")
        let parts = stripped.split(separator: "-", omittingEmptySubsequences: false)
        let total = fullData.count
        let start = Int(parts.first ?? "") ?? 0
        let rawEnd = parts.count > 1 && !parts[1].isEmpty ? (Int(parts[1]) ?? (total - 1)) : (total - 1)
        let clampedStart = max(0, min(start, total - 1))
        let clampedEnd = max(clampedStart, min(rawEnd, total - 1))
        let slice = fullData.subdata(in: clampedStart..<(clampedEnd + 1))
        return MockHTTPResponse(
            statusCode: 206,
            headers: [
                "Content-Type": mimeType,
                "Content-Length": "\(slice.count)",
                "Content-Range": "bytes \(clampedStart)-\(clampedEnd)/\(total)",
                "Accept-Ranges": "bytes"
            ],
            chunks: [slice]
        )
    }

    private func waitForFileRemoval(at url: URL) async throws {
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if !FileManager.default.fileExists(atPath: url.path) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func waitUtilityQueueBarrier() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume()
            }
        }
    }
}

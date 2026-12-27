import AVFoundation
import Combine
import Darwin
import Dispatch
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import EnglishLearning

/// 确定性步进时钟：每次调用递增 1 秒，彻底消除 `Task.sleep` 对 LRU 顺序测试带来的时序抖动。
private final class DeterministicStepClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    func next() -> Date {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(1)
        return current
    }
}

/// 线程安全整数计数器，供 `NetworkTestHarness` 后台请求回调记录各接口调用次数。
private final class OfflineTestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// 线程安全布尔开关，用于在同一 `NetworkTestHarness` 中确定性切换“在线 / 断网”或返回特定 HTTP 状态码。
private final class OfflineNetworkModeBox: @unchecked Sendable {
    enum Mode {
        case online
        case offline
        case httpError(Int)
    }

    private let lock = NSLock()
    private var mode: Mode

    init(_ initial: Mode = .online) {
        self.mode = initial
    }

    func set(_ newMode: Mode) {
        lock.lock()
        mode = newMode
        lock.unlock()
    }

    func get() -> Mode {
        lock.lock()
        defer { lock.unlock() }
        return mode
    }
}

/// O2 课文离线读听完整确定性验收测试：
/// 全部用例运行在隔离的临时目录、独立 `UserDefaults` suite 与 `MockURLProtocol` 之上，
/// 零真实网络访问、无脆弱 sleep、不触碰真实用户沙盒。
@MainActor
final class OfflineLessonReadListenTests: XCTestCase {
    private let primaryOrigin = "https://offline-o2-primary.example.invalid"
    private let secondaryOrigin = "https://offline-o2-secondary.example.invalid"

    // MARK: - 1. 主动打开课文正文+音频写穿 & 断网完整读听 & 二次命中零音频下载

    func testOpenedLessonWritesThroughTextAndAudioAndSupportsFullOfflineReadAndListen() async throws {
        let store = try makeBoundStore(username: "alice", token: "alice-token")
        let wavData = try makeSilentWAVData(durationSeconds: 1.0)
        let wavMime = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let modeBox = OfflineNetworkModeBox(.online)
        let audioDownloadCount = OfflineTestCounter()

        let harness = try NetworkTestHarness { request in
            switch modeBox.get() {
            case .offline:
                throw URLError(.notConnectedToInternet)
            case .httpError(let status):
                return MockHTTPResponse(statusCode: status)
            case .online:
                break
            }

            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(Self.sampleLessonJSON(id: "10", title: "Offline Story").utf8)])
            case "/api/v1/lessons/10/media":
                let mediaJSON = #"{"id":"99","lessonId":"10","originalName":"story.wav","contentType":"\#(wavMime)","sizeBytes":\#(wavData.count)}"#
                return MockHTTPResponse(chunks: [Data(mediaJSON.utf8)])
            case "/api/v1/media/99/content":
                audioDownloadCount.increment()
                return MockHTTPResponse(headers: ["Content-Type": wavMime], chunks: [wavData])
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        defer { withExtendedLifetime(harness) {} }

        let service = makeService(harness: harness, offlineCache: store)

        // 第一步：在线主动打开课文 → 写穿正文与音频到 O1 OfflineCacheStore。
        let firstReader = LessonModel(lessonId: "10", service: service)
        await firstReader.activate()
        await waitUntilAudioReady(firstReader.audio)

        XCTAssertEqual(firstReader.lesson?.id, "10")
        XCTAssertEqual(firstReader.lesson?.title, "Offline Story")
        XCTAssertFalse(firstReader.isOfflineSnapshot)
        XCTAssertTrue(firstReader.audio.isReady)
        XCTAssertEqual(firstReader.audio.currentFileOwnership, .borrowedCached)
        XCTAssertEqual(audioDownloadCount.current, 1)
        XCTAssertEqual(store.stats.entryCount, 2)
        XCTAssertEqual(store.stats.countsByKind[.lessonText], 1)
        XCTAssertEqual(store.stats.countsByKind[.lessonMedia], 1)
        XCTAssertGreaterThan(store.stats.totalBytes, Int64(wavData.count))
        XCTAssertEqual(store.activePinCount(forKey: OfflineCacheStore.lessonMediaKey(lessonId: "10")), 1)

        // 离开课文页：缓存文件保持完好且播放期 pin 租约归零。
        firstReader.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertEqual(store.activePinCount(forKey: OfflineCacheStore.lessonMediaKey(lessonId: "10")), 0)
        let cachedAudioAfterDeactivate = await store.audioFileURL(lessonId: "10", generation: store.generation)
        XCTAssertNotNil(cachedAudioAfterDeactivate)

        // 第二步：在线二次重进同一篇课文 → 命中本地音频缓存，零重复 `/content` 下载。
        let secondReader = LessonModel(lessonId: "10", service: service)
        await secondReader.activate()
        await waitUntilAudioReady(secondReader.audio)
        XCTAssertFalse(secondReader.isOfflineSnapshot)
        XCTAssertEqual(audioDownloadCount.current, 1, "已缓存课文二次打开不应重复下载音频")
        XCTAssertEqual(secondReader.audio.currentFileOwnership, .borrowedCached)
        secondReader.deactivate()
        await service.progressSaver(lessonId: "10").flush()

        // 第三步：切换彻底断网模式 → 回落本地缓存，正文与音频均可完整读听。
        modeBox.set(.offline)
        let offlineReader = LessonModel(lessonId: "10", service: service)
        await offlineReader.activate()
        await waitUntilAudioReady(offlineReader.audio)

        XCTAssertEqual(offlineReader.lesson?.id, "10")
        XCTAssertEqual(offlineReader.lesson?.title, "Offline Story")
        XCTAssertEqual(offlineReader.lesson?.sentences.count, 2)
        XCTAssertTrue(offlineReader.isOfflineSnapshot, "断网回落打开时应标记离线快照状态")
        XCTAssertNotNil(offlineReader.media)
        XCTAssertTrue(offlineReader.audio.isReady, "断网回落时已缓存音频应可就绪播放")
        XCTAssertEqual(offlineReader.audio.currentFileOwnership, .borrowedCached)
        XCTAssertNil(offlineReader.errorMessage)
        XCTAssertNil(offlineReader.audioErrorMessage)

        offlineReader.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    // MARK: - 2. 首页继续学习预览不算主动打开，绝不写穿

    func testHomeContinueLearningPreviewNeverWritesThroughOfflineCache() async throws {
        let store = try makeBoundStore(username: "alice", token: "alice-token")
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(Self.sampleLessonJSON(id: "10", title: "Preview Only").utf8)])
            case "/api/v1/courses/7/lessons":
                let dirJSON = #"{"items":[{"id":"10","courseId":"7","title":"Preview Only","currentVersion":2,"updatedAt":"2026-12-23T08:00:00Z","completed":false}],"nextAfterId":null}"#
                return MockHTTPResponse(chunks: [Data(dirJSON.utf8)])
            default:
                XCTFail("首页预览不应请求媒体或进度写入：\(request.url?.path ?? "")")
                return MockHTTPResponse(statusCode: 500)
            }
        }
        defer { withExtendedLifetime(harness) {} }

        let service = makeService(harness: harness, offlineCache: store)
        let homeModel = HomeLessonModel(service: service)
        let entry = LessonHistoryEntry(lesson: LessonDetail(
            id: "10",
            courseId: "7",
            title: "Preview Only",
            version: 2,
            sentences: [],
            progress: nil
        ))
        let courses = [LessonCourse(id: "7", title: "日常英语", description: "")]

        await homeModel.refresh(entry, courses: courses)
        XCTAssertEqual(homeModel.detail?.id, "10")
        XCTAssertEqual(homeModel.courseTitle, "日常英语")
        XCTAssertEqual(homeModel.lessonNumber, 1)
        XCTAssertNil(homeModel.errorMessage)

        // 核心红线断言：首页预览不算主动打开，绝不写穿正文或音频到离线缓存。
        await store.refresh()
        XCTAssertEqual(store.stats.entryCount, 0)
        XCTAssertEqual(store.stats.totalBytes, 0)
        let cachedLesson = await store.loadLesson(LessonDetail.self, lessonId: "10", generation: store.generation)
        XCTAssertNil(cachedLesson)
    }

    // MARK: - 3. 断网回落只限网络错误（401/403/404 等绝不回落）

    func testOfflineFallbackPolicyAndServiceNeverFallbackOn401403404OrBusinessErrors() async throws {
        // 策略层纯逻辑断言：仅非取消的网络传输错误允许回落。
        XCTAssertTrue(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.network(URLError(.notConnectedToInternet))))
        XCTAssertTrue(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.network(URLError(.timedOut))))
        XCTAssertTrue(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.network(URLError(.networkConnectionLost))))
        XCTAssertTrue(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: URLError(.cannotConnectToHost)))

        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.http(statusCode: 401, code: nil, message: nil)))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.http(statusCode: 403, code: nil, message: nil)))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.http(statusCode: 404, code: nil, message: nil)))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.http(statusCode: 500, code: nil, message: nil)))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.business(code: "DENIED", message: "无权限")))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.invalidResponse))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.invalidRequest("bad")))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: CancellationError()))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: URLError(.cancelled)))
        XCTAssertFalse(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: APIError.network(URLError(.cancelled))))

        // 服务与模型端到端断言：即使本机已缓存完整正文和音频，遇到 401/403/404 也绝不回落。
        let store = try makeBoundStore(username: "alice", token: "alice-token")
        let wavData = try makeSilentWAVData(durationSeconds: 0.6)
        let wavMime = try XCTUnwrap(UTType.wav.preferredMIMEType)
        _ = try await store.saveLesson(
            Data(Self.sampleLessonJSON(id: "10", title: "Cached Lesson").utf8),
            lessonId: "10",
            title: "Cached Lesson",
            contentVersion: 2,
            generation: store.generation
        )
        _ = try await store.storeAudio(
            wavData,
            lessonId: "10",
            fileExtension: "wav",
            title: "Cached Audio",
            contentVersion: 2,
            mediaId: "99",
            mimeType: wavMime,
            generation: store.generation
        )

        for forbiddenStatus in [401, 403, 404] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(statusCode: forbiddenStatus)
            }
            let service = makeService(harness: harness, offlineCache: store)

            do {
                _ = try await service.openLesson(id: "10")
                XCTFail("HTTP \(forbiddenStatus) 不允许回落本地课文正文缓存")
            } catch APIError.http(let status, _, _) {
                XCTAssertEqual(status, forbiddenStatus)
            }

            do {
                _ = try await service.resolveLessonMedia(lessonId: "10")
                XCTFail("HTTP \(forbiddenStatus) 不允许回落本地音频缓存")
            } catch APIError.http(let status, _, _) {
                XCTAssertEqual(status, forbiddenStatus)
            }

            let reader = LessonModel(lessonId: "10", service: service)
            await reader.activate()
            XCTAssertNil(reader.lesson, "HTTP \(forbiddenStatus) 时阅读模型不得展示缓存正文")
            XCTAssertNotNil(reader.errorMessage)
            XCTAssertFalse(reader.isOfflineSnapshot)
            reader.deactivate()
        }
    }

    // MARK: - 4. clearGeneration 防清空后在途写回（正文 + 音频双覆盖）

    func testClearGenerationPreventsInFlightTextAndAudioWriteBack() async throws {
        // 子场景 A：课文正文请求在途期间执行清空当前账号缓存 → 返回后绝不写回磁盘。
        do {
            let store = try makeBoundStore(username: "alice", token: "alice-token")
            let started = expectation(description: "正文 GET 已发出并挂起")
            let gate = DispatchSemaphore(value: 0)
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.url?.path, "/api/v1/lessons/10")
                started.fulfill()
                XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
                return MockHTTPResponse(chunks: [Data(Self.sampleLessonJSON(id: "10", title: "InFlight Text").utf8)])
            }
            defer { gate.signal(); withExtendedLifetime(harness) {} }

            let service = makeService(harness: harness, offlineCache: store)
            let task = Task { try await service.openLesson(id: "10") }
            await fulfillment(of: [started], timeout: 2)

            // 在请求返回前清空缓存（递增 clearGeneration）。
            let cleared = await store.clearCurrentAccount()
            XCTAssertTrue(cleared)

            gate.signal()
            let opened = try await task.value
            XCTAssertEqual(opened.lesson.id, "10")
            XCTAssertFalse(opened.isOfflineFallback)

            await store.refresh()
            XCTAssertEqual(store.stats.entryCount, 0, "清空前发起的在途正文请求返回后不得写回离线缓存")
            XCTAssertEqual(store.stats.totalBytes, 0)
        }

        // 子场景 B：音频下载在途期间执行清空当前账号缓存 → 写穿被 clearGeneration 拒绝，
        // 本次返回退回 `.ownedTemporary` 临时文件播放且磁盘 O1 缓存仍为 0 B。
        do {
            let store = try makeBoundStore(username: "alice", token: "alice-token")
            let wavData = try makeSilentWAVData(durationSeconds: 0.6)
            let wavMime = try XCTUnwrap(UTType.wav.preferredMIMEType)
            let downloadStarted = expectation(description: "音频下载已发出并挂起")
            let gate = DispatchSemaphore(value: 0)

            let harness = try NetworkTestHarness { request in
                switch request.url?.path {
                case "/api/v1/lessons/10/media":
                    let mediaJSON = #"{"id":"99","lessonId":"10","originalName":"story.wav","contentType":"\#(wavMime)","sizeBytes":\#(wavData.count)}"#
                    return MockHTTPResponse(chunks: [Data(mediaJSON.utf8)])
                case "/api/v1/media/99/content":
                    downloadStarted.fulfill()
                    XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
                    return MockHTTPResponse(headers: ["Content-Type": wavMime], chunks: [wavData])
                default:
                    return MockHTTPResponse(statusCode: 404)
                }
            }
            defer { gate.signal(); withExtendedLifetime(harness) {} }

            let service = makeService(harness: harness, offlineCache: store)
            let task = Task { try await service.resolveLessonMedia(lessonId: "10", lessonTitle: "Story", contentVersion: 1) }
            await fulfillment(of: [downloadStarted], timeout: 2)

            let cleared = await store.clearCurrentAccount()
            XCTAssertTrue(cleared)

            gate.signal()
            let resolution = try await task.value
            guard case .ready(_, let preparedFile, let isOfflineFallback) = resolution else {
                return XCTFail("预期返回可播临时文件")
            }
            XCTAssertFalse(isOfflineFallback)
            XCTAssertEqual(preparedFile.ownership, .ownedTemporary, "清空拦截写穿后应退回独占临时文件，绝不污染缓存")

            await store.refresh()
            XCTAssertEqual(store.stats.entryCount, 0)
            XCTAssertEqual(store.stats.totalBytes, 0)

            // 交给播放器后先开始监听，避免错过 reset 触发的后台删除。
            let player = LessonAudioPlayer()
            try await player.prepare(file: preparedFile, positionMs: 0)
            await resetAndAssertOwnedFileRemoved(player, url: preparedFile.url)
        }
    }

    // MARK: - 5. OfflineAudioCacheAdapter 收敛 PR#76 Library/Caches 与 O1 Application Support 双目录

    func testOfflineAudioCacheAdapterConvergesLegacyCachesAndApplicationSupport() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedDirectory(prefix: "O2-AppSupport")
        let legacyRoot = try isolatedDirectory(prefix: "O2-LegacyCaches")

        let aliceStore = OfflineCacheStore(
            defaults: defaults,
            origin: primaryOrigin,
            rootDirectory: root,
            legacyAudioCachesRootDirectory: legacyRoot
        )
        aliceStore.activate(username: "alice", token: "alice-token")
        let aliceAdapter = OfflineAudioCacheAdapter(store: aliceStore)
        let aliceLegacyDir = try XCTUnwrap(aliceStore.currentLegacyAudioDirectoryURL())
        try FileManager.default.createDirectory(at: aliceLegacyDir, withIntermediateDirectories: true)

        // 1. 在旧 PR#76 Library/Caches 目录放置健康音频文件，查询时应单向迁移到 O1 并删除旧文件。
        let legacyBytes = try makeSilentWAVData(durationSeconds: 0.5)
        let wavMime = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let legacyAudioURL = aliceLegacyDir.appendingPathComponent("99.wav")
        try legacyBytes.write(to: legacyAudioURL)

        let migrated = await aliceAdapter.cachedAudio(
            lessonId: "10",
            mediaId: "99",
            expectedSize: Int64(legacyBytes.count),
            contentType: wavMime,
            title: "Migrated Audio",
            contentVersion: 1
        )
        let match = try XCTUnwrap(migrated)
        let canonicalRootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        XCTAssertTrue(match.fileURL.path.hasPrefix(canonicalRootPath), "迁移后的路径必须位于 O1 Application Support 目录")
        XCTAssertEqual(try Data(contentsOf: match.fileURL), legacyBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyAudioURL.path), "迁移成功后应删除旧 Library/Caches 遗留文件")
        XCTAssertEqual(aliceStore.stats.countsByKind[.lessonMedia], 1)

        // 2. 新写穿音频只落盘 O1，绝不向旧 Library/Caches 目录写入任何新文件。
        let tempNewAudio = root.appendingPathComponent("download-100.wav")
        try legacyBytes.write(to: tempNewAudio)
        defer { try? FileManager.default.removeItem(at: tempNewAudio) }
        let token = try XCTUnwrap(aliceAdapter.captureWriteToken())
        let storedURL = await aliceAdapter.storeAudio(
            from: tempNewAudio,
            lessonId: "11",
            mediaId: "100",
            expectedSize: Int64(legacyBytes.count),
            contentType: wavMime,
            title: "Lesson 11 Audio",
            contentVersion: 1,
            token: token
        )
        let newO1URL = try XCTUnwrap(storedURL)
        XCTAssertTrue(newO1URL.path.hasPrefix(canonicalRootPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: aliceLegacyDir.appendingPathComponent("100.wav").path))

        // 3. 在账号 A、账号 B 与其他 origin 均放置 O1 + 旧目录文件，验证清空账号 A 时双目录归零且隔离其他账号/origin。
        try Data("leftover-a".utf8).write(to: aliceLegacyDir.appendingPathComponent("888.mp3"))

        let bobStore = OfflineCacheStore(
            defaults: defaults,
            origin: primaryOrigin,
            rootDirectory: root,
            legacyAudioCachesRootDirectory: legacyRoot
        )
        bobStore.activate(username: "bob", token: "bob-token")
        let bobLegacyDir = try XCTUnwrap(bobStore.currentLegacyAudioDirectoryURL())
        try FileManager.default.createDirectory(at: bobLegacyDir, withIntermediateDirectories: true)
        let bobLegacyFile = bobLegacyDir.appendingPathComponent("77.mp3")
        try Data("bob-legacy".utf8).write(to: bobLegacyFile)
        _ = try await bobStore.storeAudio(Data("bob-o1".utf8), lessonId: "20", generation: bobStore.generation)

        let otherOriginStore = OfflineCacheStore(
            defaults: defaults,
            origin: secondaryOrigin,
            rootDirectory: root,
            legacyAudioCachesRootDirectory: legacyRoot
        )
        otherOriginStore.activate(username: "alice", token: "alice-other")
        let otherOriginLegacyDir = try XCTUnwrap(otherOriginStore.currentLegacyAudioDirectoryURL())
        try FileManager.default.createDirectory(at: otherOriginLegacyDir, withIntermediateDirectories: true)
        let otherOriginLegacyFile = otherOriginLegacyDir.appendingPathComponent("66.mp3")
        try Data("other-origin-legacy".utf8).write(to: otherOriginLegacyFile)
        _ = try await otherOriginStore.storeAudio(Data("other-o1".utf8), lessonId: "30", generation: otherOriginStore.generation)

        // 重新绑定主 origin 的 alice 并执行清空。
        aliceStore.activate(username: "alice", token: "alice-token-2")
        let cleared = await aliceAdapter.clearCurrentAccount()
        XCTAssertTrue(cleared)
        XCTAssertEqual(aliceStore.stats.totalBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: aliceLegacyDir.path), "清空当前账号必须同步清理旧音频缓存目录")

        // 账号 B 与其他 origin 的两处目录均不受影响。
        XCTAssertTrue(FileManager.default.fileExists(atPath: bobLegacyFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherOriginLegacyFile.path))
        await bobStore.refresh()
        XCTAssertEqual(bobStore.stats.entryCount, 1)
        await otherOriginStore.refresh()
        XCTAssertEqual(otherOriginStore.stats.entryCount, 1)
    }

    // MARK: - 6. 播放器所有权 ownedTemporary / borrowedCached 三处调用方全覆盖

    func testPlayerOwnershipOwnedTemporaryAndBorrowedCachedAcrossAllThreeCallers() async throws {
        let store = try makeBoundStore(username: "alice", token: "alice-token")
        let wavData = try makeSilentWAVData(durationSeconds: 1.0)
        let wavMime = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let downloadCount = OfflineTestCounter()

        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(Self.sampleLessonJSON(id: "10", title: "Ownership Lesson").utf8)])
            case "/api/v1/lessons/10/media":
                let mediaJSON = #"{"id":"99","lessonId":"10","originalName":"own.wav","contentType":"\#(wavMime)","sizeBytes":\#(wavData.count)}"#
                return MockHTTPResponse(chunks: [Data(mediaJSON.utf8)])
            case "/api/v1/media/99/content":
                downloadCount.increment()
                return MockHTTPResponse(headers: ["Content-Type": wavMime], chunks: [wavData])
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        defer { withExtendedLifetime(harness) {} }

        let service = makeService(harness: harness, offlineCache: store)
        let mediaKey = OfflineCacheStore.lessonMediaKey(lessonId: "10")

        // 调用方 1：LessonModel（课文阅读页主播放器）
        let lessonModel = LessonModel(lessonId: "10", service: service)
        await lessonModel.activate()
        await waitUntilAudioReady(lessonModel.audio)
        let lesson = try XCTUnwrap(lessonModel.lesson)
        let cachedURLValue = await store.audioFileURL(lessonId: "10", generation: store.generation)
        let cachedURL = try XCTUnwrap(cachedURLValue)
        XCTAssertEqual(lessonModel.audio.currentFileOwnership, .borrowedCached)
        XCTAssertEqual(store.activePinCount(forKey: mediaKey), 1)
        XCTAssertEqual(downloadCount.current, 1)
        lessonModel.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path), "LessonModel 离页绝不能删除 borrowedCached 离线音频")
        XCTAssertEqual(store.activePinCount(forKey: mediaKey), 0)

        // 调用方 2：DictationPlaybackModel（听写页播放器）
        let dictationModel = DictationPlaybackModel(lesson: lesson, service: service)
        await dictationModel.load()
        await waitUntilAudioReady(dictationModel.audio)
        XCTAssertEqual(downloadCount.current, 1, "听写页应直接命中 O1 音频缓存，零重复下载")
        XCTAssertEqual(dictationModel.audio.currentFileOwnership, .borrowedCached)
        XCTAssertEqual(store.activePinCount(forKey: mediaKey), 1)
        dictationModel.deactivate()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path), "DictationPlaybackModel 离页绝不能删除 borrowedCached 离线音频")
        XCTAssertEqual(store.activePinCount(forKey: mediaKey), 0)

        // 调用方 3：LessonSpeakingReferenceModel（半屏跟读听原句播放器）
        let speakingRefModel = LessonSpeakingReferenceModel(lesson: lesson, service: service)
        await speakingRefModel.play(SpeakingTarget(
            contentVersion: lesson.version,
            sentenceIndex: 0,
            text: lesson.sentences[0].text
        ))
        await waitUntilAudioReady(speakingRefModel.audio)
        XCTAssertEqual(downloadCount.current, 1, "跟读听原句应直接命中 O1 音频缓存，零重复下载")
        XCTAssertEqual(speakingRefModel.audio.currentFileOwnership, .borrowedCached)
        XCTAssertEqual(store.activePinCount(forKey: mediaKey), 1)
        speakingRefModel.deactivate()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cachedURL.path), "LessonSpeakingReferenceModel 离页绝不能删除 borrowedCached 离线音频")
        XCTAssertEqual(store.activePinCount(forKey: mediaKey), 0)

        // 对照默认 prepare(fileURL:)：独占临时文件必须由 reset 删除，与上面的借用缓存相反。
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("owned-\(UUID().uuidString).wav")
        try wavData.write(to: tempURL)
        let tempPlayer = LessonAudioPlayer()
        try await tempPlayer.prepare(fileURL: tempURL, positionMs: 0)
        await resetAndAssertOwnedFileRemoved(tempPlayer, url: tempURL)
    }

    // MARK: - 7. LRU 容量上限淘汰 + 持久化 pin 与播放中 pin 保护

    func testLRUEvictionRespectsPersistentPinAndActivePlaybackPin() async throws {
        let clock = DeterministicStepClock()
        let store = try makeBoundStore(
            username: "alice",
            token: "alice-token",
            maxCapacityBytes: 500,
            now: { clock.next() }
        )

        let payloadA = Data(repeating: 0x41, count: 200)
        let payloadB = Data(repeating: 0x42, count: 200)
        let payloadC = Data(repeating: 0x43, count: 200)
        let payloadD = Data(repeating: 0x44, count: 200)

        // 1. 基本 LRU 顺序：写入 1、2 → 读取命中 1（刷新 lastAccessedAt）→ 写入 3（总 600 > 500）→ 淘汰最久未访问的 2。
        _ = try await store.saveLesson(payloadA, lessonId: "1", generation: store.generation)
        _ = try await store.saveLesson(payloadB, lessonId: "2", generation: store.generation)
        let touched1 = await store.loadLesson(lessonId: "1", generation: store.generation)
        XCTAssertEqual(touched1, payloadA)

        _ = try await store.saveLesson(payloadC, lessonId: "3", generation: store.generation)
        let lesson1AfterEvict = await store.loadLesson(lessonId: "1", generation: store.generation)
        let lesson2AfterEvict = await store.loadLesson(lessonId: "2", generation: store.generation)
        let lesson3AfterEvict = await store.loadLesson(lessonId: "3", generation: store.generation)
        XCTAssertNotNil(lesson1AfterEvict, "近期访问过的 lesson:1 不应被淘汰")
        XCTAssertNil(lesson2AfterEvict, "最久未访问的 lesson:2 应被 LRU 淘汰")
        XCTAssertNotNil(lesson3AfterEvict)
        XCTAssertLessThanOrEqual(store.stats.payloadBytes, 500)

        // 2. 持久化 pin 保护：固定 lesson:3（再访问 lesson:1 让 3 成为最旧），写入 4 触发淘汰 → 3 受 pin 保护保留，未固定的 1 被淘汰。
        let didPin = try await store.pin(lessonId: "3", generation: store.generation)
        XCTAssertTrue(didPin)
        _ = await store.loadLesson(lessonId: "1", generation: store.generation)
        _ = try await store.saveLesson(payloadD, lessonId: "4", generation: store.generation)
        let lesson3AfterPinEvict = await store.loadLesson(lessonId: "3", generation: store.generation)
        let lesson1AfterPinEvict = await store.loadLesson(lessonId: "1", generation: store.generation)
        XCTAssertNotNil(lesson3AfterPinEvict, "持久化 pinned 条目绝不能被 LRU 淘汰")
        XCTAssertNil(lesson1AfterPinEvict, "未固定的 lesson:1 应替 pinned 条目被淘汰")

        // 3. 播放中活跃 pin 保护：对 lesson:4 申请播放中 pin 租约，并取消 lesson:3 的持久化 pin，写入 5 触发淘汰 →
        //    正在播放中的 lesson:4 受保护不被淘汰，未保护的 lesson:3 被淘汰。
        _ = try await store.unpin(lessonId: "3", generation: store.generation)
        let playbackLease = store.acquirePlaybackPin(lessonId: "4")
        XCTAssertEqual(store.activePinCount(forKey: OfflineCacheStore.lessonTextKey(lessonId: "4")), 1)
        _ = await store.loadLesson(lessonId: "3", generation: store.generation)
        _ = try await store.saveLesson(Data(repeating: 0x45, count: 200), lessonId: "5", generation: store.generation)
        let lesson4WhilePinned = await store.loadLesson(lessonId: "4", generation: store.generation)
        let lesson3AfterUnpin = await store.loadLesson(lessonId: "3", generation: store.generation)
        XCTAssertNotNil(lesson4WhilePinned, "播放期活跃 pin 必须保护条目不被 LRU 淘汰")
        XCTAssertNil(lesson3AfterUnpin)

        // 释放播放租约后，再次写入新条目即可正常淘汰 lesson:4。
        playbackLease.release()
        XCTAssertEqual(store.activePinCount(forKey: OfflineCacheStore.lessonTextKey(lessonId: "4")), 0)
        _ = await store.loadLesson(lessonId: "5", generation: store.generation)
        _ = try await store.saveLesson(Data(repeating: 0x46, count: 200), lessonId: "6", generation: store.generation)
        let lesson4AfterRelease = await store.loadLesson(lessonId: "4", generation: store.generation)
        XCTAssertNil(lesson4AfterRelease, "释放播放租约后应恢复可被 LRU 淘汰")
    }

    // MARK: - 8. 坏文件自愈（坏正文 JSON + 0 字节/截断音频 + 无法解码的损坏音频自动清理重下）

    func testCorruptedTextAndAudioFilesSelfHealAutomatically() async throws {
        // 子场景 A：磁盘上的正文缓存被篡改为损坏 JSON → 断网读取触发自愈清理坏记录并返回原网络错误。
        do {
            let store = try makeBoundStore(username: "alice", token: "alice-token")
            let entry = try await store.saveLesson(
                Data(Self.sampleLessonJSON(id: "10", title: "Healthy").utf8),
                lessonId: "10",
                title: "Healthy",
                contentVersion: 2,
                generation: store.generation
            )
            let accountDir = try XCTUnwrap(store.currentAccountDirectoryURL())
            try Data("{corrupted-json".utf8).write(to: accountDir.appendingPathComponent(entry.relativePath))

            let harness = try NetworkTestHarness { _ in throw URLError(.notConnectedToInternet) }
            let service = makeService(harness: harness, offlineCache: store)
            do {
                _ = try await service.openLesson(id: "10")
                XCTFail("坏正文缓存不能被当作有效快照返回")
            } catch {
                XCTAssertTrue(OfflineFallbackPolicy.shouldFallbackToOfflineCache(for: error))
            }
            await store.refresh()
            XCTAssertEqual(store.stats.entryCount, 0, "损坏正文缓存应已被自动自愈清除")
        }

        // 子场景 B：0 字节音频与截断音频在查询阶段直接自愈清理。
        do {
            let store = try makeBoundStore(username: "alice", token: "alice-token")
            let adapter = OfflineAudioCacheAdapter(store: store)
            let audioEntry = try await store.storeAudio(
                Data("12345678".utf8),
                lessonId: "10",
                fileExtension: "wav",
                mediaId: "99",
                mimeType: "audio/wav",
                generation: store.generation
            )
            // 截断检测（磁盘 8 字节 != 服务端声明 100 字节）→ 自动清理。
            let truncatedHit = await adapter.cachedAudio(lessonId: "10", mediaId: "99", expectedSize: 100)
            XCTAssertNil(truncatedHit)
            XCTAssertEqual(store.stats.entryCount, 0)

            // 0 字节文件检测 → 自动清理。
            _ = try await store.storeAudio(
                Data("1234".utf8),
                lessonId: "10",
                fileExtension: "wav",
                mediaId: "99",
                mimeType: "audio/wav",
                generation: store.generation
            )
            let accountDir = try XCTUnwrap(store.currentAccountDirectoryURL())
            try Data().write(to: accountDir.appendingPathComponent(audioEntry.relativePath))
            let emptyHit = await adapter.cachedAudio(lessonId: "10", mediaId: "99")
            XCTAssertNil(emptyHit)
            XCTAssertEqual(store.stats.entryCount, 0)
        }

        // 子场景 C：磁盘音频非空但为无法解码的垃圾字节 → LessonModel 播放装载失败后自动清理坏缓存并重下健康 WAV 恢复。
        do {
            let store = try makeBoundStore(username: "alice", token: "alice-token")
            let healthyWAV = try makeSilentWAVData(durationSeconds: 0.8)
            let wavMime = try XCTUnwrap(UTType.wav.preferredMIMEType)
            let garbageBytes = Data("THIS_IS_NOT_A_VALID_WAV_STREAM_1234567890".utf8)

            // 预置一个非空但不可解码的损坏缓存（不带 expectedSize 使其进入 AVFoundation 解码自愈闭环）。
            _ = try await store.storeAudio(
                garbageBytes,
                lessonId: "10",
                fileExtension: "wav",
                title: "Corrupted Cached Audio",
                contentVersion: 2,
                mediaId: "99",
                mimeType: wavMime,
                generation: store.generation
            )

            let redownloadCount = OfflineTestCounter()
            let harness = try NetworkTestHarness { request in
                switch request.url?.path {
                case "/api/v1/lessons/10":
                    return MockHTTPResponse(chunks: [Data(Self.sampleLessonJSON(id: "10", title: "Self Heal").utf8)])
                case "/api/v1/lessons/10/media":
                    // 故意省略 sizeBytes，验证解码层坏文件自愈闭环而非仅靠大小校验。
                    let mediaJSON = #"{"id":"99","lessonId":"10","originalName":"heal.wav","contentType":"\#(wavMime)"}"#
                    return MockHTTPResponse(chunks: [Data(mediaJSON.utf8)])
                case "/api/v1/media/99/content":
                    redownloadCount.increment()
                    return MockHTTPResponse(headers: ["Content-Type": wavMime], chunks: [healthyWAV])
                case "/api/v1/me/lessons/10/progress":
                    return MockHTTPResponse(statusCode: 204)
                default:
                    return MockHTTPResponse(statusCode: 404)
                }
            }
            defer { withExtendedLifetime(harness) {} }

            let service = makeService(harness: harness, offlineCache: store)
            let model = LessonModel(lessonId: "10", service: service)
            await model.activate()
            await waitUntilAudioReady(model.audio)

            XCTAssertEqual(redownloadCount.current, 1, "解码坏缓存失败后应自动清理并触发 1 次重新下载")
            XCTAssertTrue(model.audio.isReady)
            XCTAssertNil(model.audioErrorMessage)
            XCTAssertEqual(model.audio.currentFileOwnership, .borrowedCached)

            // 验证磁盘缓存已被健康的 WAV 覆盖修复。
            let healedURLValue = await store.audioFileURL(lessonId: "10", generation: store.generation)
            let healedURL = try XCTUnwrap(healedURLValue)
            XCTAssertEqual(try Data(contentsOf: healedURL), healthyWAV)

            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
        }
    }

    // MARK: - 测试夹具与辅助函数

    private func makeBoundStore(
        username: String,
        token: String,
        maxCapacityBytes: Int64 = OfflineCacheStore.defaultMaxCapacityBytes,
        now: @escaping @Sendable () -> Date = { Date() }
    ) throws -> OfflineCacheStore {
        let defaults = try isolatedDefaults()
        let root = try isolatedDirectory(prefix: "OfflineLessonO2")
        let store = OfflineCacheStore(
            defaults: defaults,
            origin: primaryOrigin,
            rootDirectory: root,
            maxCapacityBytes: maxCapacityBytes,
            now: now
        )
        store.activate(username: username, token: token)
        return store
    }

    private func makeService(harness: NetworkTestHarness, offlineCache: OfflineCacheStore) -> LessonsService {
        let client = APIClient(
            tokenStore: InMemoryTokenStore(token: "offline-o2-token"),
            session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(),
            sessionContext: SessionContext()
        )
        return LessonsService(client: client, offlineCache: offlineCache)
    }

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "OfflineLessonReadListenTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func isolatedDirectory(prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
        }
        return directory
    }

    private func makeSilentWAVData(durationSeconds: Double) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("o2-silent-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let sampleRate: Double = 44_100
        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        samples.initialize(repeating: 0, count: Int(frameCount))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private func waitUntilAudioReady(_ audio: LessonAudioPlayer) async {
        if audio.isReady { return }
        let ready = expectation(description: "AVPlayer 音频准备就绪")
        let observation = audio.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [ready], timeout: 5)
    }

    private func resetAndAssertOwnedFileRemoved(_ player: LessonAudioPlayer, url: URL) async {
        // 播放器析构也会清理文件；保留到断言结束，确保验证的是 reset 的效果。
        defer { withExtendedLifetime(player) {} }
        guard player.currentFileOwnership == .ownedTemporary else {
            return XCTFail("reset 前播放器应持有独占临时文件：\(url.path)")
        }

        // O_EVTONLY 只打开文件来监听事件，不读取音频；打开成功也证明 reset 前文件存在。
        let path = url.path
        let descriptor = Darwin.open(path, O_EVTONLY)
        guard descriptor >= 0 else {
            let errorCode = errno
            return XCTFail("无法打开待监听的临时文件：\(path)；errno=\(errorCode)")
        }

        let registered = XCTestExpectation(description: "已注册临时文件删除监听")
        let deleted = XCTestExpectation(description: "已收到临时文件删除事件")
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: .delete, queue: .global(qos: .utility)
        )
        source.setRegistrationHandler { @Sendable in registered.fulfill() }
        source.setEventHandler { @Sendable in
            // 收到一次删除事件就停止监听，避免重复履行同一个期望。
            source.cancel()
            deleted.fulfill()
        }
        // 由取消回调负责关闭描述符，避免监听器还在使用它时提前关闭。
        source.setCancelHandler { @Sendable in _ = Darwin.close(descriptor) }
        defer { source.cancel() }
        source.activate()

        // 确认监听已注册才 reset：后台删除可能立刻完成，事后注册会错过通知。
        let registrationResult = await XCTWaiter.fulfillment(of: [registered], timeout: 20)
        guard registrationResult == .completed else {
            return XCTFail("未能注册临时文件删除监听：\(path)；等待结果：\(registrationResult)")
        }
        player.reset()

        // 通知只用来唤醒测试。即使通知迟到，只要原路径已消失就算通过；反之仍要报错。
        let deletionResult = await XCTWaiter.fulfillment(of: [deleted], timeout: 20)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: path),
            "独占临时文件应在播放器 reset 后删除：\(path)；等待结果：\(deletionResult)"
        )
    }

    nonisolated private static func sampleLessonJSON(id: String, title: String) -> String {
        """
        {
          "id": "\(id)",
          "courseId": "7",
          "title": "\(title)",
          "version": 2,
          "sentences": [
            {"text": "Hello offline world.", "translation": "你好离线世界。", "startMs": 0, "endMs": 400},
            {"text": "Reading works without network.", "translation": "断网也能正常阅读。", "startMs": 400, "endMs": 800}
          ],
          "progress": {
            "contentVersion": 2,
            "sentenceIndex": 0,
            "positionMs": 0,
            "completed": false
          }
        }
        """
    }
}

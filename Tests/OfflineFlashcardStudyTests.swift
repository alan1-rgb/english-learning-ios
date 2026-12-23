import Foundation
import XCTest
@testable import EnglishLearning

/// 线程安全的延迟交付盒：在 `@Sendable` 的 `onStartDefer` 闭包中安全暂存和释放放行闭包，
/// 避免直接捕获局部 `var` 触发 Swift 并发可变捕获编译错误。
private final class DeferredDeliveryBox: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable () -> Void)?

    func store(_ delivery: @escaping @Sendable () -> Void) {
        lock.lock()
        handler = delivery
        lock.unlock()
    }

    func fire() {
        lock.lock()
        let action = handler
        handler = nil
        lock.unlock()
        action?()
    }
}

/// 线程安全步进时钟，用于确定性验证指数退避与 5 次自动重试上限，零 sleep 延迟。
private final class MutableTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
}

/// 线程安全计数器，用于精确统计后台滑窗预拉的请求卡片集合与并发峰值。
private final class PrefetchMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var activeWordRequests = 0
    private var peakWordConcurrency = 0
    private var requestedWordIDs: [String] = []
    private var requestedPreviewIDs: [String] = []

    func enterWordRequest(_ id: String) {
        lock.lock()
        requestedWordIDs.append(id)
        activeWordRequests += 1
        if activeWordRequests > peakWordConcurrency {
            peakWordConcurrency = activeWordRequests
        }
        lock.unlock()
    }

    func leaveWordRequest() {
        lock.lock()
        activeWordRequests = max(0, activeWordRequests - 1)
        lock.unlock()
    }

    func recordPreviewRequest(_ id: String) {
        lock.lock()
        requestedPreviewIDs.append(id)
        lock.unlock()
    }

    func snapshot() -> (wordIDs: [String], previewIDs: [String], peakConcurrency: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (requestedWordIDs, requestedPreviewIDs, peakWordConcurrency)
    }
}

/// O3 闪卡离线可练、受控预拉、本机暂存、冲突分类与幂等补传端到端测试。
@MainActor
final class OfflineFlashcardStudyTests: XCTestCase {
    private func makeOfflineContext(
        origin: String = "https://o3-study.example.invalid",
        username: String = "learner",
        token: String = "study-test-token",
        clock: MutableTestClock = MutableTestClock()
    ) throws -> (cache: OfflineCacheStore, queue: OfflineReviewQueueStore, snapshots: StudyOfflineSnapshotStore) {
        let suiteName = "OfflineFlashcardStudyTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OfflineFlashcardStudy-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let cache = OfflineCacheStore(defaults: defaults, origin: origin, rootDirectory: root, now: { clock.now })
        cache.activate(username: username, token: token)
        let queue = OfflineReviewQueueStore(offlineCache: cache, now: { clock.now })
        queue.syncAccountBinding()
        let snapshots = StudyOfflineSnapshotStore(cacheStore: cache, now: { clock.now })
        return (cache, queue, snapshots)
    }

    func testErrorClassifierDistinguishesRetryableBackoffPermanentConflictAndAuthPause() {
        // 永久冲突出队：409 / 404 / 400 / 422 / business
        for status in [409, 404, 400, 422] {
            let disposition = OfflineReviewSyncErrorClassifier.classify(
                APIError.http(statusCode: status, code: nil, message: "rejected-\(status)")
            )
            if case .permanentConflictDequeue = disposition {
                // 符合预期
            } else {
                XCTFail("HTTP \(status) 必须分类为 permanentConflictDequeue，实际为 \(disposition)")
            }
        }
        if case .permanentConflictDequeue = OfflineReviewSyncErrorClassifier.classify(
            APIError.business(code: "INVALID", message: "业务拒绝")
        ) {} else {
            XCTFail("APIError.business 必须分类为 permanentConflictDequeue")
        }

        // 可重试退避：传输层网络错 / 500 / 503 / 429 / decoding / invalidResponse
        let retryableErrors: [Error] = [
            URLError(.notConnectedToInternet),
            APIError.network(URLError(.timedOut)),
            APIError.http(statusCode: 500, code: nil, message: nil),
            APIError.http(statusCode: 503, code: nil, message: nil),
            APIError.http(statusCode: 429, code: nil, message: nil),
            APIError.decoding(NSError(domain: "test", code: 1)),
            APIError.invalidResponse
        ]
        for error in retryableErrors {
            let disposition = OfflineReviewSyncErrorClassifier.classify(error)
            if case .retryableWithBackoff = disposition {
                // 符合预期
            } else {
                XCTFail("\(error) 必须分类为 retryableWithBackoff，实际为 \(disposition)")
            }
        }

        // 401 鉴权暂停
        XCTAssertEqual(
            OfflineReviewSyncErrorClassifier.classify(APIError.http(statusCode: 401, code: nil, message: nil)),
            .unauthorizedPause
        )

        // 取消无惩罚
        XCTAssertEqual(OfflineReviewSyncErrorClassifier.classify(CancellationError()), .cancelledNoPenalty)
        XCTAssertEqual(OfflineReviewSyncErrorClassifier.classify(URLError(.cancelled)), .cancelledNoPenalty)
    }

    func testWindowPrefetchCapsAt20CardsAndConcurrency4AndSkipsFreshSnapshots() async throws {
        // 构造 30 张卡片：首卡 + 后台预拉只允许覆盖前 20 张（1...20），第 21...30 张不得发起请求。
        let ids = (1...30).map(String.init)
        let server = try StudyMockServer(ids: ids)
        let metrics = PrefetchMetrics()

        let harness = try NetworkTestHarness { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/api/v1/words/") {
                let id = String(path.split(separator: "/").last ?? "")
                metrics.enterWordRequest(id)
                let response = try server.handle(request)
                metrics.leaveWordRequest()
                return response
            }
            if path.hasPrefix("/api/v1/study/cards/"), path.hasSuffix("/preview") {
                let parts = path.split(separator: "/")
                let id = String(parts[parts.count - 2])
                metrics.recordPreviewRequest(id)
                return try server.handle(request)
            }
            return try server.handle(request)
        }

        let (cache, queue, snapshots) = try makeOfflineContext()
        let context = SessionContext()
        let service = studyTestService(harness, context: context)
        let model = StudyModel(
            service: service,
            sessionContext: context,
            offlineCache: cache,
            reviewQueue: queue
        )

        await model.loadIfNeeded()
        await model.waitForPrefetchIfRunning()

        let firstRun = metrics.snapshot()
        let fetchedSet = Set(firstRun.wordIDs)
        XCTAssertEqual(fetchedSet.count, StudyModel.prefetchWindowSize, "预拉窗口必须严格限制为前 20 张卡片")
        XCTAssertEqual(fetchedSet, Set((1...20).map(String.init)))
        XCTAssertLessThanOrEqual(firstRun.peakConcurrency, StudyModel.prefetchBatchSize, "后台预拉并发数不得超过 4")
        for outOfWindowID in 21...30 {
            XCTAssertFalse(fetchedSet.contains("\(outOfWindowID)"), "超出前 20 张窗口的卡片 \(outOfWindowID) 不应被预拉")
        }

        let bundle = await snapshots.loadCardsBundle()
        XCTAssertEqual(bundle.count, 20)

        // 再次用全新 StudyModel 同范围加载同一批队列：已有且版本 >= card.version 的前 20 张中，
        // 除首卡正常在线拉取外，其余 19 张后台预拉应全部命中新鲜度跳过（零多余预拉请求）。
        let beforeSecondCount = metrics.snapshot().wordIDs.count
        let secondServer = try StudyMockServer(ids: ids)
        let secondMetrics = PrefetchMetrics()
        let secondHarness = try NetworkTestHarness { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/api/v1/words/") {
                let id = String(path.split(separator: "/").last ?? "")
                secondMetrics.enterWordRequest(id)
                let response = try secondServer.handle(request)
                secondMetrics.leaveWordRequest()
                return response
            }
            return try secondServer.handle(request)
        }
        let secondModel = StudyModel(
            service: studyTestService(secondHarness, context: context),
            sessionContext: context,
            offlineCache: cache,
            reviewQueue: queue
        )
        await secondModel.loadIfNeeded()
        await secondModel.waitForPrefetchIfRunning()

        XCTAssertEqual(beforeSecondCount, 20)
        XCTAssertEqual(secondMetrics.snapshot().wordIDs, ["1"], "已有新鲜缓存的 2~20 号卡必须跳过，仅首卡发一次请求")
    }

    func testWindowPrefetchAbortsOnFirstNetworkErrorWithoutPollutingUIError() async throws {
        // 构造 20 张卡片：首卡在线成功，后台预拉第 1 批（卡 2~5）遭遇断网，必须立刻中止后续批次且不污染 errorMessage。
        let ids = (1...20).map(String.init)
        let server = try StudyMockServer(ids: ids)
        let metrics = PrefetchMetrics()

        let harness = try NetworkTestHarness { request in
            let path = request.url?.path ?? ""
            if path.hasPrefix("/api/v1/words/") {
                let id = String(path.split(separator: "/").last ?? "")
                metrics.enterWordRequest(id)
                defer { metrics.leaveWordRequest() }
                if id != "1" {
                    return MockHTTPResponse(error: URLError(.notConnectedToInternet))
                }
            }
            if path.hasPrefix("/api/v1/study/cards/"), path.hasSuffix("/preview") {
                let parts = path.split(separator: "/")
                let id = String(parts[parts.count - 2])
                if id != "1" {
                    return MockHTTPResponse(error: URLError(.notConnectedToInternet))
                }
            }
            return try server.handle(request)
        }

        let (cache, queue, _) = try makeOfflineContext()
        let context = SessionContext()
        let model = StudyModel(
            service: studyTestService(harness, context: context),
            sessionContext: context,
            offlineCache: cache,
            reviewQueue: queue
        )

        await model.loadIfNeeded()
        await model.waitForPrefetchIfRunning()

        let requestedIDs = Set(metrics.snapshot().wordIDs)
        XCTAssertNil(model.errorMessage, "后台预拉断网失败绝不能污染前台 errorMessage")
        XCTAssertTrue(requestedIDs.contains("1"))
        // 首卡 + 最多首批 4 张（2~5）即应中止，绝不打满全部 20 张。
        XCTAssertLessThanOrEqual(requestedIDs.count, 1 + StudyModel.prefetchBatchSize)
    }

    func testOfflineFallbackShowsOnlyCompleteCachedCardsAndRejectsHTTPErrors() async throws {
        let (cache, queue, snapshots) = try makeOfflineContext()
        let writeToken = try XCTUnwrap(snapshots.captureWriteToken())

        // 手工写入含 3 张卡的队列快照，但只缓存前 2 张完整快照（101、102），103 未缓存。
        let queueData = try StudyMockServer.queue(["101", "102", "103"])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let cachedQueue = try decoder.decode(StudyQueue.self, from: queueData)
        await snapshots.saveQueue(cachedQueue, scope: .all, token: writeToken)

        let schedule = StudyPreview.Schedule(due: "2026-12-06T00:10:00Z", lastReview: "2026-12-06T00:00:00Z")
        let ratingMap = Dictionary(uniqueKeysWithValues: StudyRating.allCases.map { ($0.previewKey, schedule) })
        await snapshots.upsertCardSnapshots(
            [
                (
                    StudyWord(id: "101", word: "word-101", phonetic: "/101/", definition: "def-101", translation: "释义101", pos: "n."),
                    StudyPreview(wordId: "101", version: 7, ratings: ratingMap)
                ),
                (
                    StudyWord(id: "102", word: "word-102", phonetic: "/102/", definition: "def-102", translation: "释义102", pos: "v."),
                    StudyPreview(wordId: "102", version: 8, ratings: ratingMap)
                )
            ],
            token: writeToken
        )

        // 1. 断网（URLError.notConnectedToInternet）：仅回落前 2 张完整缓存卡，排除未缓存的 103。
        let offlineHarness = try NetworkTestHarness { _ in
            MockHTTPResponse(error: URLError(.notConnectedToInternet))
        }
        let context = SessionContext()
        let offlineModel = StudyModel(
            service: studyTestService(offlineHarness, context: context),
            sessionContext: context,
            offlineCache: cache,
            reviewQueue: queue
        )
        await offlineModel.loadIfNeeded()
        XCTAssertTrue(offlineModel.isOfflineMode)
        XCTAssertEqual(offlineModel.cards.map(\.wordId), ["101", "102"])
        XCTAssertEqual(offlineModel.word?.id, "101")
        XCTAssertEqual(offlineModel.preview?.version, 7)
        XCTAssertNil(offlineModel.errorMessage)

        // 2. HTTP 401 / 403 / 404 / 500 绝不误回落离线缓存。
        for statusCode in [401, 403, 404, 500] {
            let errorHarness = try NetworkTestHarness { _ in
                MockHTTPResponse(statusCode: statusCode)
            }
            let model = StudyModel(
                service: studyTestService(errorHarness, context: context),
                sessionContext: context,
                offlineCache: cache,
                reviewQueue: queue
            )
            await model.loadIfNeeded()
            XCTAssertFalse(model.isOfflineMode, "HTTP \(statusCode) 绝不能回落离线缓存")
            XCTAssertTrue(model.cards.isEmpty)
            XCTAssertNotNil(model.errorMessage)
        }
    }

    func testOfflineFlashcardRatingEnqueuesPersistsAndAdvancesWithoutFabricatingCompletion() async throws {
        let server = try StudyMockServer(ids: ["101", "102"])
        // 在线加载并完成预拉后，第 1 次 review 遇到 HTTP 503（必须保持原地重试），第 2 次遇到断网（必须暂存并推进）。
        server.reviewResponses = [
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(error: URLError(.notConnectedToInternet))
        ]
        let harness = try NetworkTestHarness(handler: server.handle)
        let (cache, queue, snapshots) = try makeOfflineContext()
        let context = SessionContext()
        let model = StudyModel(
            service: studyTestService(harness, context: context),
            sessionContext: context,
            offlineCache: cache,
            reviewQueue: queue
        )

        await model.loadIfNeeded()
        await model.waitForPrefetchIfRunning()

        // 1. 503 必须保持原地 pending 重试语义，不得误入离线队列。
        model.flip()
        await model.rate(.good)
        XCTAssertTrue(model.hasPendingReview)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(queue.pendingCount, 0)
        let firstPostKey = try XCTUnwrap(harness.requests.last { $0.httpMethod == "POST" }?.value(forHTTPHeaderField: "Idempotency-Key"))

        // 2. 重试原提交时遭遇传输层断网：沿用同一个 Idempotency-Key 原子暂存，不虚增 completedCount，立即推进到 102。
        await model.retryReview()
        XCTAssertTrue(model.isOfflineMode)
        XCTAssertFalse(model.hasPendingReview)
        XCTAssertEqual(queue.pendingCount, 1)
        XCTAssertEqual(queue.items.first?.idempotencyKey.uuidString, firstPostKey, "断网转入离线队列必须沿用原 Idempotency-Key")
        XCTAssertEqual(model.completedCount, 0, "离线暂存绝不可伪造服务端 completedCount")
        XCTAssertNil(model.lastCompletedCard, "离线暂存绝不可伪造 lastCompletedCard")
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.word?.id, "102")
        XCTAssertNotNil(model.preview)
        // 101 的旧预览快照已失效，防止断网用旧版本号重刷。
        let invalidated = await snapshots.loadCardSnapshot(wordId: "101")
        XCTAssertNil(invalidated)

        // 3. 在离线模式下直接给 102 评分：继续原子入队，零额外网络请求。
        let requestCountBeforeOfflineRate = harness.requests.count
        model.flip()
        await model.rate(.easy)
        XCTAssertEqual(harness.requests.count, requestCountBeforeOfflineRate, "已处于离线模式时直接本地暂存，不发无效网络请求")
        XCTAssertEqual(queue.pendingCount, 2)
        XCTAssertEqual(queue.items.map(\.wordId), ["101", "102"])
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(model.cards.isEmpty)
        XCTAssertTrue(model.isComplete)
    }

    func testSpellingModeOfflineDisablesSubmissionWithoutLeakingAnswerAndSwitchesToFlashcard() async throws {
        let server = try StudyMockServer(ids: ["101", "102"])
        let onlineHarness = try NetworkTestHarness(handler: server.handle)
        let (cache, queue, _) = try makeOfflineContext()
        let context = SessionContext()

        // 先在线加载缓存 2 张卡。
        let warmModel = StudyModel(
            service: studyTestService(onlineHarness, context: context),
            sessionContext: context,
            offlineCache: cache,
            reviewQueue: queue
        )
        await warmModel.loadIfNeeded()
        await warmModel.waitForPrefetchIfRunning()

        // 断网加载进入离线模式。
        let offlineHarness = try NetworkTestHarness { _ in
            MockHTTPResponse(error: URLError(.notConnectedToInternet))
        }
        let model = StudyModel(
            service: studyTestService(offlineHarness, context: context),
            sessionContext: context,
            offlineCache: cache,
            reviewQueue: queue
        )
        await model.loadIfNeeded()
        XCTAssertTrue(model.isOfflineMode)

        model.changeMode(.spelling)
        XCTAssertTrue(model.isSpellingDisabledOffline)
        XCTAssertFalse(model.canEditAnswer)
        XCTAssertFalse(model.canCheckSpelling)
        XCTAssertFalse(model.canSubmitSpelling)
        XCTAssertNil(model.spellingCheck, "离线态绝不伪造拼写判题结果")

        let countBefore = offlineHarness.requests.count
        await model.checkSpelling()
        XCTAssertEqual(offlineHarness.requests.count, countBefore)

        // 一键切回闪卡继续离线练习。
        model.switchToFlashcardFromOfflineSpelling()
        XCTAssertEqual(model.mode, .flashcard)
        XCTAssertFalse(model.isSpellingDisabledOffline)
        model.flip()
        XCTAssertTrue(model.canRate)
    }

    func testIdempotentSyncAcrossRestartAndConflictDequeueContinuesFIFO() async throws {
        let clock = MutableTestClock()
        let (cache, queue, snapshots) = try makeOfflineContext(clock: clock)
        let writeToken = try XCTUnwrap(snapshots.captureWriteToken())
        let schedule = StudyPreview.Schedule(due: "2026-12-06T00:10:00Z", lastReview: "2026-12-06T00:00:00Z")
        let ratingMap = Dictionary(uniqueKeysWithValues: StudyRating.allCases.map { ($0.previewKey, schedule) })
        await snapshots.upsertCardSnapshots(
            [
                (
                    StudyWord(id: "101", word: "word-101", phonetic: nil, definition: nil, translation: "一", pos: nil),
                    StudyPreview(wordId: "101", version: 7, ratings: ratingMap)
                )
            ],
            token: writeToken
        )

        // 离线顺序入队 3 条记录。
        let key1 = UUID()
        let key2 = UUID()
        let key3 = UUID()
        _ = try await queue.enqueueFlashcard(wordId: "101", wordText: "word-101", expectedVersion: 7, rating: .good, idempotencyKey: key1)
        _ = try await queue.enqueueFlashcard(wordId: "102", wordText: "word-102", expectedVersion: 7, rating: .hard, idempotencyKey: key2)
        _ = try await queue.enqueueFlashcard(wordId: "103", wordText: "word-103", expectedVersion: 7, rating: .easy, idempotencyKey: key3)

        // 模拟杀进程冷启动：重新构造队列仓储，确认 3 条记录与原幂等键完整恢复。
        let restartedQueue = OfflineReviewQueueStore(offlineCache: cache, now: { clock.now })
        await restartedQueue.loadFromDisk()
        XCTAssertEqual(restartedQueue.items.map(\.idempotencyKey), [key1, key2, key3])

        // 服务端脚本：101 成功(200)、102 永久版本冲突(409)、103 成功(200)。
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        server.reviewResponses = [
            MockHTTPResponse(chunks: [try StudyMockServer.reviewResult(wordId: "101", version: 8, rating: .good)]),
            MockHTTPResponse(statusCode: 409, chunks: [Data(#"{"code":"CARD_VERSION_CONFLICT","message":"版本冲突"}"#.utf8)]),
            MockHTTPResponse(chunks: [try StudyMockServer.reviewResult(wordId: "103", version: 8, rating: .easy)])
        ]
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let monitor = ManualNetworkMonitor(isOnline: true)
        let coordinator = OfflineReviewSyncCoordinator(
            service: studyTestService(harness, context: context),
            queueStore: restartedQueue,
            snapshotStore: snapshots,
            networkMonitor: monitor,
            sessionContext: context,
            now: { clock.now },
            startMonitoringImmediately: false
        )

        let result = await coordinator.syncNow(manual: false)
        XCTAssertEqual(result.savedCount, 2)
        XCTAssertEqual(result.discardedConflictCount, 1, "409 冲突必须立即出队并继续处理后续 103")
        XCTAssertEqual(result.retryableFailureCount, 0)
        XCTAssertEqual(restartedQueue.pendingCount, 0)

        // 核对 FIFO 顺序与每条请求头携带的 Idempotency-Key 与离线冻结键 100% 一致。
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }, [
            key1.uuidString, key2.uuidString, key3.uuidString
        ])
        // 同步成功后本地旧预览快照已失效。
        let snapshot101 = await snapshots.loadCardSnapshot(wordId: "101")
        XCTAssertNil(snapshot101)
    }

    func testRetryableFailureAppliesExponentialBackoffStopsBatchPausesAt5AndManualRetryRecovers() async throws {
        let clock = MutableTestClock()
        let (cache, queue, snapshots) = try makeOfflineContext(clock: clock)

        let key1 = UUID()
        let key2 = UUID()
        _ = try await queue.enqueueFlashcard(wordId: "101", wordText: "word-101", expectedVersion: 7, rating: .good, idempotencyKey: key1)
        _ = try await queue.enqueueFlashcard(wordId: "102", wordText: "word-102", expectedVersion: 7, rating: .easy, idempotencyKey: key2)

        // 前 5 次请求返回 503（可重试退避），随后 2 次返回 200 成功。
        let server = try StudyMockServer(ids: ["101", "102"])
        server.reviewResponses = [
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(chunks: [try StudyMockServer.reviewResult(wordId: "101", version: 8, rating: .good)]),
            MockHTTPResponse(chunks: [try StudyMockServer.reviewResult(wordId: "102", version: 8, rating: .easy)])
        ]
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let monitor = ManualNetworkMonitor(isOnline: true)
        let expectedBackoffs: [TimeInterval] = [5, 15, 45, 120, 300]
        let coordinator = OfflineReviewSyncCoordinator(
            service: studyTestService(harness, context: context),
            queueStore: queue,
            snapshotStore: snapshots,
            networkMonitor: monitor,
            sessionContext: context,
            backoffSeconds: expectedBackoffs,
            maxAutoAttempts: 5,
            now: { clock.now },
            startMonitoringImmediately: false
        )

        // 第 1~5 次自动尝试：每次遇 503 必须“遇阻即止”（不打第 2 条 102），且在冷却期内自动同步零请求。
        for attempt in 1...5 {
            let beforePosts = harness.requests.filter { $0.httpMethod == "POST" }.count
            let run = await coordinator.syncNow(manual: false)
            XCTAssertEqual(run.retryableFailureCount, 1)
            let afterPosts = harness.requests.filter { $0.httpMethod == "POST" }.count
            XCTAssertEqual(afterPosts - beforePosts, 1, "遇阻即止：单轮只应发送队首 1 条请求，绝不把后续队列撞墙")
            XCTAssertEqual(queue.items.first?.idempotencyKey, key1, "重试必须冻结保留原 Idempotency-Key")
            XCTAssertEqual(queue.items.first?.attemptCount, attempt)
            XCTAssertEqual(queue.items.first?.status, .failedRetryable)

            let delay = expectedBackoffs[attempt - 1]
            // 冷却期内再次自动触发必须零请求防空转。
            clock.advance(by: delay - 1)
            _ = await coordinator.syncNow(manual: false)
            XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, afterPosts, "退避冷却期内不得发起请求")
            // 推进过冷却期，准备下一次。
            clock.advance(by: 2)
        }

        // 达 5 次上限后自动暂停：即使再过很久，自动触发仍零请求。
        XCTAssertTrue(coordinator.isAutoRetryPaused)
        XCTAssertTrue(coordinator.needsManualRetry)
        let postsAtPause = harness.requests.filter { $0.httpMethod == "POST" }.count
        clock.advance(by: 1000)
        _ = await coordinator.syncNow(manual: false)
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, postsAtPause, "自动暂停后绝不空转")

        // 用户手动重试：重置退避与暂停态，沿用原 Idempotency-Key 一次把两条全部补传成功。
        let manualResult = await coordinator.syncNow(manual: true)
        XCTAssertEqual(manualResult.savedCount, 2)
        XCTAssertEqual(queue.pendingCount, 0)
        XCTAssertFalse(coordinator.isAutoRetryPaused)
        XCTAssertFalse(coordinator.needsManualRetry)

        // 核对最后两次成功请求依然使用原始冻结 key1 与 key2。
        let allPostKeys = harness.requests
            .filter { $0.httpMethod == "POST" }
            .compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(allPostKeys.suffix(2), [key1.uuidString, key2.uuidString])
    }

    func testUnauthorizedPausesWithoutPenaltySingleFlightAccountSwitchAndZeroURLCache() async throws {
        // 回归确认全局 APISession 保持禁用系统 URLCache。
        XCTAssertNil(APISession.shared.configuration.urlCache)

        let clock = MutableTestClock()
        let (cache, queue, snapshots) = try makeOfflineContext(clock: clock)
        let key1 = UUID()
        _ = try await queue.enqueueFlashcard(wordId: "101", wordText: "word-101", expectedVersion: 7, rating: .good, idempotencyKey: key1)

        // 1. 收到 401：不丢弃记录、不递增 attemptCount，暂停自动同步。
        let unauthHarness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401)
        }
        let context1 = SessionContext()
        let unauthCoordinator = OfflineReviewSyncCoordinator(
            service: studyTestService(unauthHarness, context: context1),
            queueStore: queue,
            snapshotStore: snapshots,
            networkMonitor: ManualNetworkMonitor(isOnline: true),
            sessionContext: context1,
            now: { clock.now },
            startMonitoringImmediately: false
        )
        let unauthResult = await unauthCoordinator.syncNow(manual: false)
        XCTAssertTrue(unauthResult.pausedForAuth)
        XCTAssertTrue(unauthCoordinator.isAutoRetryPaused)
        XCTAssertEqual(queue.pendingCount, 1)
        XCTAssertEqual(queue.items.first?.attemptCount, 0, "401 鉴权过期不得惩罚性递增失败次数")

        // 2. 单飞互斥：使用非阻塞 onStartDefer 挂起首请求，确认并发触发第二次 syncNow 直接短路不发第二包。
        let requestStarted = expectation(description: "first sync request started")
        let deliveryBox = DeferredDeliveryBox()
        let singleFlightHarness = try NetworkTestHarness { _ in
            MockHTTPResponse(
                chunks: [try StudyMockServer.reviewResult(wordId: "101", version: 8, rating: .good)],
                onStartDefer: { deliver in
                    deliveryBox.store(deliver)
                    requestStarted.fulfill()
                }
            )
        }
        let context2 = SessionContext()
        let sfCoordinator = OfflineReviewSyncCoordinator(
            service: studyTestService(singleFlightHarness, context: context2),
            queueStore: queue,
            snapshotStore: snapshots,
            networkMonitor: ManualNetworkMonitor(isOnline: true),
            sessionContext: context2,
            now: { clock.now },
            startMonitoringImmediately: false
        )
        let firstTask = Task { await sfCoordinator.syncNow(manual: true) }
        await fulfillment(of: [requestStarted], timeout: 2.0)

        let concurrentResult = await sfCoordinator.syncNow(manual: true)
        XCTAssertTrue(concurrentResult.skippedBecauseBusyOrOffline, "单飞锁必须拒绝并发重放")
        XCTAssertEqual(singleFlightHarness.requests.count, 1)

        deliveryBox.fire()

        let firstResult = await firstTask.value
        XCTAssertEqual(firstResult.savedCount, 1)
        XCTAssertEqual(queue.pendingCount, 0)

        // 3. 会话切换/代次推进后：旧协调器绝不发送跨号请求。
        _ = try await queue.enqueueFlashcard(wordId: "102", wordText: "word-102", expectedVersion: 7, rating: .good)
        context2.advance()
        let afterSwitchResult = await sfCoordinator.syncNow(manual: true)
        XCTAssertTrue(afterSwitchResult.skippedBecauseBusyOrOffline)
        XCTAssertEqual(singleFlightHarness.requests.count, 1, "会话切换后旧协调器不得再发任何请求")
    }

    func testNetworkTransitionOfflineToOnlineTriggersAutoSync() async throws {
        let clock = MutableTestClock()
        let (cache, queue, snapshots) = try makeOfflineContext(clock: clock)
        _ = try await queue.enqueueFlashcard(wordId: "101", wordText: "word-101", expectedVersion: 7, rating: .good)

        let syncedExpectation = expectation(description: "auto sync converged on reconnect")
        let server = try StudyMockServer(ids: ["101"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let monitor = ManualNetworkMonitor(isOnline: false)

        let coordinator = OfflineReviewSyncCoordinator(
            service: studyTestService(harness, context: context),
            queueStore: queue,
            snapshotStore: snapshots,
            networkMonitor: monitor,
            sessionContext: context,
            now: { clock.now },
            startMonitoringImmediately: true,
            onSyncConverged: { result in
                if result.savedCount == 1 {
                    syncedExpectation.fulfill()
                }
            }
        )

        // 离线态不自动同步。
        XCTAssertFalse(coordinator.isOnline)
        XCTAssertEqual(harness.requests.count, 0)

        // 模拟网络从离线恢复为在线：自动触发 FIFO 补传并收敛归零。
        monitor.setOnline(true)
        await fulfillment(of: [syncedExpectation], timeout: 2.0)
        XCTAssertTrue(coordinator.isOnline)
        XCTAssertEqual(queue.pendingCount, 0)
        XCTAssertEqual(server.reviewBodies.count, 1)
        coordinator.stop()
    }
}

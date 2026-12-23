import Foundation
import XCTest
@testable import EnglishLearning

/// O3 离线待同步评分队列仓储测试：
/// 覆盖未绑定防线、pending-reviews.json 受控元数据孤儿登记、清空保护（保留未同步评分 / 空队列精确归零）、
/// 200 MiB LRU 免疫保护、多账号/多 origin 隔离与重登恢复、同词去重、500 条硬上限及损坏/软链降级。
@MainActor
final class OfflineReviewQueueStoreTests: XCTestCase {
    private func makeFixture(
        origin: String = "https://o3-queue.example.invalid",
        maxCapacityBytes: Int64 = OfflineCacheStore.defaultMaxCapacityBytes
    ) throws -> (defaults: UserDefaults, root: URL, cache: OfflineCacheStore, queue: OfflineReviewQueueStore) {
        let suiteName = "OfflineReviewQueueStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OfflineReviewQueue-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let cache = OfflineCacheStore(
            defaults: defaults,
            origin: origin,
            rootDirectory: root,
            maxCapacityBytes: maxCapacityBytes
        )
        let queue = OfflineReviewQueueStore(offlineCache: cache)
        return (defaults, root, cache, queue)
    }

    func testUnboundRejectsEnqueueAndDoesNotCreateFiles() async throws {
        let (_, root, _, queue) = try makeFixture()
        XCTAssertFalse(queue.isBound)
        XCTAssertEqual(queue.pendingCount, 0)

        do {
            _ = try await queue.enqueueFlashcard(
                wordId: "101",
                wordText: "apple",
                expectedVersion: 3,
                rating: .good
            )
            XCTFail("未绑定账号时严禁入队写盘")
        } catch let error as OfflineReviewQueueError {
            XCTAssertEqual(error, .unbound)
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testPendingReviewsFileRegisteredAsKnownMetadataAndNotOrphan() async throws {
        let (_, _, cache, queue) = try makeFixture(origin: "https://plain-origin.example.invalid")
        cache.activate(username: "alice-secret-user", token: "token-alice")
        queue.syncAccountBinding()
        await queue.loadFromDisk()

        let record = try await queue.enqueueFlashcard(
            wordId: "101",
            wordText: "abandon",
            expectedVersion: 5,
            rating: .good
        )
        XCTAssertEqual(queue.pendingCount, 1)
        XCTAssertEqual(queue.items.first?.idempotencyKey, record.idempotencyKey)

        let pendingURL = try XCTUnwrap(cache.currentPendingReviewsFileURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path))
        // 验证路径绝不包含明文用户名或明文 origin。
        XCTAssertFalse(pendingURL.path.contains("alice-secret-user"))
        XCTAssertFalse(pendingURL.path.contains("plain-origin.example.invalid"))

        // 核对 OfflineCacheStore 扫描：pending-reviews.json 计入 totalBytes 与 pendingReviewsBytes，但不计为孤儿文件。
        await cache.refresh()
        XCTAssertGreaterThan(cache.stats.pendingReviewsBytes, 0)
        XCTAssertEqual(cache.stats.totalBytes, cache.stats.pendingReviewsBytes)
        XCTAssertEqual(cache.stats.orphanFileCount, 0, "pending-reviews.json 已登记为受控元数据，绝不能计入 orphanFileCount")
        XCTAssertFalse(cache.stats.hasClearableCache, "仅剩受保护的待同步评分时，不应标记为存在可清理只读缓存")
    }

    func testClearCurrentAccountPreservesPendingReviewsByDefaultAndZeroesWhenEmpty() async throws {
        let (_, _, cache, queue) = try makeFixture()
        cache.activate(username: "learner", token: "token-1")
        queue.syncAccountBinding()
        await queue.loadFromDisk()

        // 1. 同时写入只读课文缓存、人为孤儿文件与一条待同步评分。
        _ = try await cache.saveLesson(
            Data("{\"id\":\"lesson-1\"}".utf8),
            lessonId: "lesson-1",
            title: "Lesson 1",
            generation: cache.generation
        )
        let accountDir = try XCTUnwrap(cache.currentAccountDirectoryURL())
        let strayOrphanURL = accountDir.appendingPathComponent("stray-orphan.tmp")
        try Data("orphan-bytes".utf8).write(to: strayOrphanURL)

        let frozenKey = UUID()
        _ = try await queue.enqueueFlashcard(
            wordId: "201",
            wordText: "resilient",
            expectedVersion: 7,
            rating: .hard,
            idempotencyKey: frozenKey
        )

        await cache.refresh()
        XCTAssertEqual(cache.stats.entryCount, 1)
        XCTAssertEqual(cache.stats.orphanFileCount, 1, "只应统计真正的孤儿文件 stray-orphan.tmp，不含 pending-reviews.json")
        XCTAssertGreaterThan(cache.stats.pendingReviewsBytes, 0)

        // 2. 执行默认「清空当前账号缓存」（preservePendingReviews = true）：
        // 只读缓存与孤儿文件全部清零，但 pending-reviews.json 必须完好保留。
        let cleared = await cache.clearCurrentAccount()
        XCTAssertTrue(cleared)
        XCTAssertEqual(cache.stats.entryCount, 0)
        XCTAssertEqual(cache.stats.payloadBytes, 0)
        XCTAssertEqual(cache.stats.manifestBytes, 0)
        XCTAssertEqual(cache.stats.orphanFileCount, 0)
        XCTAssertGreaterThan(cache.stats.pendingReviewsBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: strayOrphanURL.path))

        // 重建队列仓储验证磁盘上的待同步评分与原 Idempotency-Key 完好无损。
        let reloadedQueue = OfflineReviewQueueStore(offlineCache: cache)
        await reloadedQueue.loadFromDisk()
        XCTAssertEqual(reloadedQueue.pendingCount, 1)
        XCTAssertEqual(reloadedQueue.items.first?.idempotencyKey, frozenKey)
        XCTAssertEqual(reloadedQueue.items.first?.wordId, "201")
        XCTAssertEqual(reloadedQueue.items.first?.rating, .hard)

        // 3. 当待同步队列清空归零后，pending-reviews.json 自动移除，再次清空可使账号目录彻底归零 0 B。
        try await reloadedQueue.remove(idempotencyKey: frozenKey)
        XCTAssertEqual(reloadedQueue.pendingCount, 0)
        let clearedAfterEmpty = await cache.clearCurrentAccount()
        XCTAssertTrue(clearedAfterEmpty)
        XCTAssertEqual(cache.stats.totalBytes, 0)
        XCTAssertEqual(cache.stats.pendingReviewsBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: accountDir.path))
    }

    func testLRUEvictionUnderCapacityPressureNeverEvictsPendingReviews() async throws {
        // 仅给 200 字节容量配额，连续写入多条只读缓存强制触发 LRU 淘汰。
        let (_, _, cache, queue) = try makeFixture(maxCapacityBytes: 200)
        cache.activate(username: "learner", token: "token-lru")
        queue.syncAccountBinding()
        await queue.loadFromDisk()

        let frozenKey = UUID()
        _ = try await queue.enqueueFlashcard(
            wordId: "301",
            wordText: "persist",
            expectedVersion: 9,
            rating: .easy,
            idempotencyKey: frozenKey
        )

        for idx in 1...4 {
            _ = try await cache.storeAudio(
                Data(repeating: UInt8(idx), count: 160),
                lessonId: "audio-\(idx)",
                generation: cache.generation
            )
        }

        // 只读音频已被 LRU 淘汰至配额内，但待同步评分文件完好无损。
        XCTAssertLessThanOrEqual(cache.stats.payloadBytes, 200)
        let pendingURL = try XCTUnwrap(cache.currentPendingReviewsFileURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: pendingURL.path))

        let reloadedQueue = OfflineReviewQueueStore(offlineCache: cache)
        await reloadedQueue.loadFromDisk()
        XCTAssertEqual(reloadedQueue.items.map(\.idempotencyKey), [frozenKey])
    }

    func testAccountAndOriginIsolationAndReloginRestoration() async throws {
        let (defaults, root, cacheA, queueA) = try makeFixture(origin: "https://origin-a.example.invalid")
        cacheA.activate(username: "alice", token: "token-a")
        queueA.syncAccountBinding()
        await queueA.loadFromDisk()

        let aliceKey = UUID()
        _ = try await queueA.enqueueFlashcard(
            wordId: "401",
            wordText: "hello",
            expectedVersion: 2,
            rating: .good,
            idempotencyKey: aliceKey
        )
        XCTAssertEqual(queueA.pendingCount, 1)

        // 1. 登出/401：内存清零但磁盘保留。
        cacheA.reset()
        queueA.reset()
        XCTAssertEqual(queueA.pendingCount, 0)
        XCTAssertFalse(queueA.isBound)

        // 2. 切换账号 B：完全看不到账号 A 的待同步评分。
        cacheA.activate(username: "bob", token: "token-b")
        queueA.syncAccountBinding()
        await queueA.loadFromDisk()
        XCTAssertEqual(queueA.pendingCount, 0)
        XCTAssertFalse(queueA.contains(wordId: "401"))

        // 3. 相同用户名但不同 origin：物理隔离不可见。
        let otherOriginCache = OfflineCacheStore(
            defaults: defaults,
            origin: "https://origin-b.example.invalid",
            rootDirectory: root
        )
        let otherOriginQueue = OfflineReviewQueueStore(offlineCache: otherOriginCache)
        otherOriginCache.activate(username: "alice", token: "token-a-other")
        otherOriginQueue.syncAccountBinding()
        await otherOriginQueue.loadFromDisk()
        XCTAssertEqual(otherOriginQueue.pendingCount, 0)

        // 4. 账号 A 重新登录：冷启动自动恢复原待同步评分与冻结 Idempotency-Key。
        let restartedCacheA = OfflineCacheStore(
            defaults: defaults,
            origin: "https://origin-a.example.invalid",
            rootDirectory: root
        )
        let restartedQueueA = OfflineReviewQueueStore(offlineCache: restartedCacheA)
        restartedCacheA.activate(username: "alice", token: "token-a-2")
        restartedQueueA.syncAccountBinding()
        await restartedQueueA.loadFromDisk()
        XCTAssertEqual(restartedQueueA.pendingCount, 1)
        XCTAssertEqual(restartedQueueA.items.first?.idempotencyKey, aliceKey)
        XCTAssertEqual(restartedQueueA.items.first?.wordId, "401")
    }

    func testIdempotencyKeyFrozenDeduplicationAndMax500Limit() async throws {
        let (_, _, cache, queue) = try makeFixture()
        cache.activate(username: "heavy-user", token: "token-500")
        queue.syncAccountBinding()
        await queue.loadFromDisk()

        // 同 wordId 重复入队返回既有记录与原 Idempotency-Key，不产生重复条数。
        let firstKey = UUID()
        let first = try await queue.enqueueFlashcard(
            wordId: "1",
            wordText: "word-1",
            expectedVersion: 1,
            rating: .good,
            idempotencyKey: firstKey
        )
        let duplicate = try await queue.enqueueFlashcard(
            wordId: "1",
            wordText: "word-1",
            expectedVersion: 1,
            rating: .again,
            idempotencyKey: UUID()
        )
        XCTAssertEqual(duplicate.idempotencyKey, first.idempotencyKey)
        XCTAssertEqual(duplicate.rating, .good)
        XCTAssertEqual(queue.pendingCount, 1)

        // 填满单账号 500 条硬上限。
        for id in 2...OfflineReviewQueueStore.maxPendingCount {
            _ = try await queue.enqueueFlashcard(
                wordId: "\(id)",
                wordText: "word-\(id)",
                expectedVersion: 1,
                rating: .good
            )
        }
        XCTAssertEqual(queue.pendingCount, OfflineReviewQueueStore.maxPendingCount)

        // 第 501 条必须拒绝并抛出 queueFull，且原有 500 条一条不丢。
        do {
            _ = try await queue.enqueueFlashcard(
                wordId: "501",
                wordText: "word-501",
                expectedVersion: 1,
                rating: .easy
            )
            XCTFail("超出 500 条上限时必须拒绝入队而非静默丢弃旧记录")
        } catch let error as OfflineReviewQueueError {
            XCTAssertEqual(error, .queueFull(limit: OfflineReviewQueueStore.maxPendingCount))
        }
        XCTAssertEqual(queue.pendingCount, OfflineReviewQueueStore.maxPendingCount)
        XCTAssertEqual(queue.items.first?.wordId, "1")
        XCTAssertEqual(queue.items.first?.idempotencyKey, firstKey)
    }

    func testCorruptedQueueFileAndSymlinkDegradeSafelyWithoutCrash() async throws {
        let (_, root, cache, queue) = try makeFixture()
        cache.activate(username: "corrupt-user", token: "token-c")
        let accountDir = try XCTUnwrap(cache.currentAccountDirectoryURL())
        try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
        let pendingURL = accountDir.appendingPathComponent(OfflineCachePathPolicy.pendingReviewsFileName)

        // 1. 损坏 JSON：标记 isCorrupted 且不崩溃，可通过 clearCurrentAccountQueue 修复。
        try Data("{not-valid-json".utf8).write(to: pendingURL)
        queue.syncAccountBinding()
        await queue.loadFromDisk()
        XCTAssertTrue(queue.isCorrupted)
        XCTAssertEqual(queue.pendingCount, 0)

        try await queue.clearCurrentAccountQueue()
        XCTAssertFalse(queue.isCorrupted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingURL.path))

        // 2. 符号链接防护：将 pending-reviews.json 指向外部文件时拒绝读取并标记损坏。
        let outsideFile = root.appendingPathComponent("outside-secret.json")
        try Data("{\"schemaVersion\":1}".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(at: pendingURL, withDestinationURL: outsideFile)
        queue.syncAccountBinding()
        await queue.loadFromDisk()
        XCTAssertTrue(queue.isCorrupted)
        XCTAssertEqual(queue.pendingCount, 0)
    }
}

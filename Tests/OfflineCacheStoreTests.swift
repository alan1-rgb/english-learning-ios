import Foundation
import XCTest
@testable import EnglishLearning

/// 用于 100% 确定性测试“写入进入磁盘临界区后触发清空，放行后不得迟到写回”的异步门闩。
/// 使用纯 `actor` 实现，无 `sleep` 且天然满足 `Sendable` 并发安全。
private actor OfflineWriteCommitGate {
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var hasEntered = false
    private var isReleased = false

    func enterAndWait() async {
        hasEntered = true
        enteredContinuation?.resume()
        enteredContinuation = nil
        if isReleased { return }
        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
    }

    func waitUntilEntered() async {
        if hasEntered { return }
        await withCheckedContinuation { continuation in
            enteredContinuation = continuation
        }
    }

    func release() {
        isReleased = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

/// 离线缓存基础仓库（O1）确定性单元测试。
/// 全部测试使用独立临时目录与独立 `UserDefaults` suite，零网络访问，teardown 自动清理，不触碰真实用户沙盒。
@MainActor
final class OfflineCacheStoreTests: XCTestCase {
    private let primaryOrigin = "https://offline-primary.example.invalid"
    private let secondaryOrigin = "https://offline-secondary.example.invalid"

    func testUnboundStoreRejectsWritesClearAndDoesNotCreateDirectory() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()
        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)

        XCTAssertFalse(store.isBound)
        XCTAssertNil(store.currentAccountDirectoryURL())
        XCTAssertEqual(store.stats.totalBytes, 0)
        XCTAssertEqual(store.stats.entryCount, 0)

        // 未绑定身份时禁止写入磁盘，也不应静默创建账号目录。
        do {
            _ = try await store.saveLesson(
                Data("{}".utf8),
                lessonId: "lesson-1",
                generation: store.generation
            )
            XCTFail("未绑定账号时写入应抛出 unbound 错误")
        } catch let error as OfflineCacheError {
            XCTAssertEqual(error, .unbound)
        }

        let cleared = await store.clearCurrentAccount()
        XCTAssertFalse(cleared)

        // 传入未知 token 尝试恢复仍保持未绑定。
        store.restore(token: "unknown-token")
        XCTAssertFalse(store.isBound)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testAccountsInSameOriginArePhysicallyIsolatedAndHidePlaintext() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()
        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)

        let aliceUsername = "alice-secret-name"
        let bobUsername = "bob-secret-name"

        store.activate(username: aliceUsername, token: "alice-token")
        let aliceDir = try XCTUnwrap(store.currentAccountDirectoryURL())
        // 物理路径中绝不能泄露明文用户名或服务器地址。
        XCTAssertFalse(aliceDir.path.contains(aliceUsername))
        XCTAssertFalse(aliceDir.path.contains("offline-primary.example.invalid"))

        let aliceData = Data(#"{"owner":"alice"}"#.utf8)
        _ = try await store.saveLesson(
            aliceData,
            lessonId: "shared-lesson",
            title: "Alice 课文",
            contentVersion: 1,
            generation: store.generation
        )
        XCTAssertEqual(store.stats.entryCount, 1)

        // 切换到账号 B，写入完全相同的 lessonId，验证物理目录与可见内容彻底隔离。
        store.activate(username: bobUsername, token: "bob-token")
        let bobDir = try XCTUnwrap(store.currentAccountDirectoryURL())
        XCTAssertNotEqual(aliceDir, bobDir)
        await store.refresh()
        XCTAssertEqual(store.stats.entryCount, 0)
        XCTAssertEqual(store.stats.totalBytes, 0)

        let bobData = Data(#"{"owner":"bob","extra":"longer-payload"}"#.utf8)
        _ = try await store.saveLesson(
            bobData,
            lessonId: "shared-lesson",
            title: "Bob 课文",
            contentVersion: 2,
            generation: store.generation
        )

        let loadedBob = await store.loadLesson(lessonId: "shared-lesson", generation: store.generation)
        XCTAssertEqual(loadedBob, bobData)

        // 重新激活 A 后，A 只看到自己的缓存，未被 B 覆盖。
        store.activate(username: aliceUsername, token: "alice-token-2")
        await store.refresh()
        let loadedAlice = await store.loadLesson(lessonId: "shared-lesson", generation: store.generation)
        XCTAssertEqual(loadedAlice, aliceData)
        XCTAssertEqual(store.manifest.sortedEntries.first?.title, "Alice 课文")
    }

    func testDifferentOriginsIsolateIdentityDataAndClear() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()

        let first = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        first.activate(username: "alice", token: "same-token")
        _ = try await first.saveLesson(
            Data(#"{"origin":"primary"}"#.utf8),
            lessonId: "lesson-1",
            generation: first.generation
        )

        let second = OfflineCacheStore(defaults: defaults, origin: secondaryOrigin, rootDirectory: root)
        // 不同服务器地址不能靠相同 token 跨 origin 恢复身份。
        second.restore(token: "same-token")
        XCTAssertFalse(second.isBound)

        second.activate(username: "alice", token: "same-token")
        await second.refresh()
        XCTAssertEqual(second.stats.entryCount, 0)
        _ = try await second.saveLesson(
            Data(#"{"origin":"secondary"}"#.utf8),
            lessonId: "lesson-1",
            generation: second.generation
        )

        // 清空第二服务器不应对第一服务器造成任何影响。
        let clearedSecond = await second.clearCurrentAccount()
        XCTAssertTrue(clearedSecond)
        XCTAssertEqual(second.stats.totalBytes, 0)

        let restoredFirst = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        restoredFirst.restore(token: "same-token")
        await restoredFirst.refresh()
        XCTAssertTrue(restoredFirst.isBound)
        XCTAssertEqual(restoredFirst.stats.entryCount, 1)
        let firstPayload = await restoredFirst.loadLesson(lessonId: "lesson-1", generation: restoredFirst.generation)
        XCTAssertEqual(firstPayload, Data(#"{"origin":"primary"}"#.utf8))
    }

    func testTrimmedUsernameAndTokenRotationPreserveCacheAndInvalidateOldToken() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()

        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        store.activate(username: "  alice \n", token: "old-token")
        let firstDir = try XCTUnwrap(store.currentAccountDirectoryURL())
        _ = try await store.saveLesson(
            Data(#"{"lesson":1}"#.utf8),
            lessonId: "l1",
            generation: store.generation
        )

        // 空白用户名应安全解绑，不能产生匿名目录。
        store.activate(username: "   ", token: "blank-token")
        XCTAssertFalse(store.isBound)

        // 同用户名换新 token 重新登录：复用原物理目录并保留既有缓存。
        let relogin = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        relogin.activate(username: "alice", token: "new-token")
        XCTAssertEqual(relogin.currentAccountDirectoryURL(), firstDir)
        await relogin.refresh()
        XCTAssertEqual(relogin.stats.entryCount, 1)

        // 旧 token 恢复必须被拒绝并解绑。
        let restarted = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        restarted.restore(token: "old-token")
        XCTAssertFalse(restarted.isBound)
        XCTAssertEqual(restarted.stats.entryCount, 0)

        // 新 token 可正确恢复。
        restarted.restore(token: "new-token")
        await restarted.refresh()
        XCTAssertTrue(restarted.isBound)
        XCTAssertEqual(restarted.stats.entryCount, 1)
    }

    func testUpgradeMigratesFromLessonHistoryAndReadingIdentities() async throws {
        // 场景 1：从 LessonHistoryStore 已有身份无缝迁移。
        do {
            let defaults = try isolatedDefaults()
            let root = try isolatedRootDirectory()
            let history = LessonHistoryStore(defaults: defaults, origin: primaryOrigin)
            history.activate(username: "alice", token: "existing-token")

            let upgraded = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
            upgraded.restore(token: "existing-token")
            XCTAssertTrue(upgraded.isBound)
            let migratedDir = try XCTUnwrap(upgraded.currentAccountDirectoryURL())
            _ = try await upgraded.saveLesson(Data("ok".utf8), lessonId: "m1", generation: upgraded.generation)

            // 迁移后脱离旧身份仍可独立恢复，且与正常 activate 指向同一物理目录。
            history.reset()
            let relaunched = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
            relaunched.restore(token: "existing-token")
            XCTAssertTrue(relaunched.isBound)
            XCTAssertEqual(relaunched.currentAccountDirectoryURL(), migratedDir)

            relaunched.activate(username: "alice", token: "rotated-token")
            XCTAssertEqual(relaunched.currentAccountDirectoryURL(), migratedDir)
        }

        // 场景 2：仅有 TTSReadingPreferences 身份时同样无缝迁移；错 token 与跨 origin 拒绝。
        do {
            let defaults = try isolatedDefaults()
            let root = try isolatedRootDirectory()
            let preferences = TTSReadingPreferences(defaults: defaults, origin: primaryOrigin)
            preferences.activate(username: "bob", token: "reading-token")

            let wrongTokenStore = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
            wrongTokenStore.restore(token: "wrong-token")
            XCTAssertFalse(wrongTokenStore.isBound)

            let otherOriginStore = OfflineCacheStore(defaults: defaults, origin: secondaryOrigin, rootDirectory: root)
            otherOriginStore.restore(token: "reading-token")
            XCTAssertFalse(otherOriginStore.isBound)

            let matchingStore = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
            matchingStore.restore(token: "reading-token")
            XCTAssertTrue(matchingStore.isBound)
        }
    }

    func testGenerationBlocksLateWritesAfterResetOrAccountSwitch() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()
        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)

        store.activate(username: "alice", token: "alice-token")
        let aliceGeneration = store.generation

        // 模拟切到账号 B 后，账号 A 的旧写入迟到。
        store.activate(username: "bob", token: "bob-token")
        XCTAssertNotEqual(store.generation, aliceGeneration)

        do {
            _ = try await store.saveLesson(
                Data("late-alice".utf8),
                lessonId: "late-1",
                generation: aliceGeneration
            )
            XCTFail("旧账号代次的迟到写入必须被拒绝")
        } catch let error as OfflineCacheError {
            XCTAssertEqual(error, .staleGeneration)
        }

        await store.refresh()
        XCTAssertEqual(store.stats.entryCount, 0)
        XCTAssertEqual(store.stats.totalBytes, 0)

        // 模拟登出（reset）后，登出前捕获的代次同样无法写入。
        let bobGeneration = store.generation
        store.reset()
        XCTAssertFalse(store.isBound)
        do {
            _ = try await store.storeAudio(
                Data([0x01, 0x02]),
                lessonId: "late-audio",
                generation: bobGeneration
            )
            XCTFail("reset 后旧代次写入必须被拒绝")
        } catch let error as OfflineCacheError {
            XCTAssertEqual(error, .unbound)
        }
    }

    func testClearGenerationBlocksLateWriteBothExplicitlyAndConcurrently() async throws {
        // 1. 显式传入清空前捕获的 clearGeneration，清空后写入被立即拒绝。
        do {
            let defaults = try isolatedDefaults()
            let root = try isolatedRootDirectory()
            let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
            store.activate(username: "alice", token: "token")
            let generationBeforeClear = store.generation
            let clearGenerationBeforeClear = store.clearGeneration

            _ = try await store.saveLesson(
                Data("before-clear".utf8),
                lessonId: "l1",
                generation: generationBeforeClear,
                clearGeneration: clearGenerationBeforeClear
            )

            let cleared = await store.clearCurrentAccount()
            XCTAssertTrue(cleared)
            XCTAssertGreaterThan(store.clearGeneration, clearGenerationBeforeClear)

            do {
                _ = try await store.saveLesson(
                    Data("stale-after-clear".utf8),
                    lessonId: "l2",
                    generation: generationBeforeClear,
                    clearGeneration: clearGenerationBeforeClear
                )
                XCTFail("清空前的 clearGeneration 不允许在清空后继续写入")
            } catch let error as OfflineCacheError {
                XCTAssertEqual(error, .staleGeneration)
            }

            await store.refresh()
            XCTAssertEqual(store.stats.totalBytes, 0)
            XCTAssertEqual(store.stats.entryCount, 0)
        }

        // 2. 确定性并发竞态：写任务已进入后台磁盘 worker、尚未落盘提交时，主线程执行 clearCurrentAccount()；
        //    放行后写任务必须识别 clearGeneration 已变更并中止，绝不把旧数据写回已清空的账号目录。
        do {
            let defaults = try isolatedDefaults()
            let root = try isolatedRootDirectory()
            let gate = OfflineWriteCommitGate()
            let store = OfflineCacheStore(
                defaults: defaults,
                origin: primaryOrigin,
                rootDirectory: root,
                beforeWriteCommitHook: {
                    await gate.enterAndWait()
                }
            )
            store.activate(username: "alice", token: "token")
            let activeGeneration = store.generation
            let accountDir = try XCTUnwrap(store.currentAccountDirectoryURL())

            let inFlightWrite = Task<Void, Error> {
                _ = try await store.saveLesson(
                    Data("in-flight-before-clear".utf8),
                    lessonId: "race-lesson",
                    generation: activeGeneration
                )
            }

            // 等待写任务确实进入后台提交前门闩，再执行清空。
            await gate.waitUntilEntered()
            let cleared = await store.clearCurrentAccount()
            XCTAssertTrue(cleared)

            // 放行在途写任务，它必须抛 staleGeneration 且不得落盘或污染内存。
            await gate.release()
            do {
                try await inFlightWrite.value
                XCTFail("清空前发起的在途写入在放行后应被 clearGeneration 拦截")
            } catch let error as OfflineCacheError {
                XCTAssertEqual(error, .staleGeneration)
            }

            XCTAssertFalse(FileManager.default.fileExists(atPath: accountDir.path))
            await store.refresh()
            XCTAssertEqual(store.stats.totalBytes, 0)
            XCTAssertEqual(store.stats.entryCount, 0)
        }
    }

    func testRealDiskStatsCoverMultipleKindsOrphansMissingPayloadsAndCorruptedManifest() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()
        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        store.activate(username: "alice", token: "token")
        let accountDir = try XCTUnwrap(store.currentAccountDirectoryURL())

        let lessonPayload = Data(repeating: 0x41, count: 120)
        let audioPayload = Data(repeating: 0x42, count: 350)
        let vocabPayload = Data(repeating: 0x43, count: 80)

        let lessonEntry = try await store.saveLesson(
            lessonPayload,
            lessonId: "101",
            title: "Lesson 101",
            generation: store.generation
        )
        _ = try await store.storeAudio(
            audioPayload,
            lessonId: "101",
            fileExtension: "mp3",
            title: "Lesson 101 Audio",
            generation: store.generation
        )
        _ = try await store.storePayload(
            vocabPayload,
            key: "vocab:core",
            kind: .vocabulary,
            fileExtension: "json",
            title: "核心词表",
            generation: store.generation
        )

        XCTAssertEqual(store.stats.entryCount, 3)
        XCTAssertEqual(store.stats.payloadBytes, 120 + 350 + 80)
        XCTAssertGreaterThan(store.stats.manifestBytes, 0)
        XCTAssertEqual(store.stats.totalBytes, store.stats.payloadBytes + store.stats.manifestBytes)
        XCTAssertEqual(store.stats.countsByKind[.lessonText], 1)
        XCTAssertEqual(store.stats.countsByKind[.lessonMedia], 1)
        XCTAssertEqual(store.stats.countsByKind[.vocabulary], 1)
        XCTAssertEqual(store.stats.bytesByKind[.lessonText], 120)
        XCTAssertEqual(store.stats.bytesByKind[.lessonMedia], 350)
        XCTAssertEqual(store.stats.bytesByKind[.vocabulary], 80)
        XCTAssertEqual(store.stats.orphanFileCount, 0)
        XCTAssertEqual(store.stats.missingPayloadCount, 0)
        XCTAssertFalse(store.isManifestCorrupted)

        // 1. 注入一个未在 manifest 登记的孤儿文件，验证真实总字节与孤儿计数准确。
        let orphanURL = accountDir.appendingPathComponent("blobs/orphan.tmp")
        let orphanData = Data(repeating: 0x55, count: 200)
        try orphanData.write(to: orphanURL)

        // 2. 删除一条合法条目的磁盘载荷文件，验证缺失计数与有效条目数扣减。
        let lessonFileURL = accountDir.appendingPathComponent(lessonEntry.relativePath)
        try FileManager.default.removeItem(at: lessonFileURL)

        await store.refresh()
        XCTAssertEqual(store.stats.entryCount, 2)
        XCTAssertEqual(store.stats.orphanFileCount, 1)
        XCTAssertEqual(store.stats.missingPayloadCount, 1)
        XCTAssertEqual(store.stats.payloadBytes, 350 + 80 + 200)
        XCTAssertEqual(store.stats.totalBytes, store.stats.payloadBytes + store.stats.manifestBytes)
        XCTAssertFalse(store.isManifestCorrupted)

        // 3. 破坏 manifest.json 为非法 JSON：不崩溃、标记损坏、仍真实统计磁盘占用，清空后恢复健康。
        let manifestURL = accountDir.appendingPathComponent(OfflineCachePathPolicy.manifestFileName)
        try Data("{broken-json".utf8).write(to: manifestURL)
        await store.refresh()
        XCTAssertTrue(store.isManifestCorrupted)
        XCTAssertEqual(store.stats.entryCount, 0)
        XCTAssertGreaterThan(store.stats.totalBytes, 0)

        // 4. schemaVersion 不兼容同样安全降级为损坏态。
        try Data(#"{"schemaVersion":99,"entries":{}}"#.utf8).write(to: manifestURL)
        await store.refresh()
        XCTAssertTrue(store.isManifestCorrupted)

        let cleared = await store.clearCurrentAccount()
        XCTAssertTrue(cleared)
        XCTAssertFalse(store.isManifestCorrupted)
        XCTAssertEqual(store.stats.totalBytes, 0)
        XCTAssertTrue(store.stats.isEmpty)
    }

    func testPathTraversalAndSymlinkProtection() async throws {
        // 1. 路径策略单元测试：拒绝穿越、绝对路径、反斜杠与非 blobs 前缀。
        XCTAssertNil(OfflineCachePathPolicy.validatedRelativePath(""))
        XCTAssertNil(OfflineCachePathPolicy.validatedRelativePath("/etc/passwd"))
        XCTAssertNil(OfflineCachePathPolicy.validatedRelativePath("../outside.txt"))
        XCTAssertNil(OfflineCachePathPolicy.validatedRelativePath("manifest.json"))
        XCTAssertNil(OfflineCachePathPolicy.validatedRelativePath("blobs/../manifest.json"))
        XCTAssertNil(OfflineCachePathPolicy.validatedRelativePath("blobs/sub/../../escape.bin"))
        XCTAssertNil(OfflineCachePathPolicy.validatedRelativePath("blobs\\escape.bin"))
        XCTAssertEqual(
            OfflineCachePathPolicy.validatedRelativePath("blobs/abc.json"),
            "blobs/abc.json"
        )

        // 2. 篡改 UserDefaults 中的 accountKey 为目录穿越路径，restore 必须拒绝。
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()
        let namespace = OfflineCachePathPolicy.digest(primaryOrigin)
        let tamperedIdentity: [String: String] = [
            "tokenDigest": OfflineCachePathPolicy.digest("valid-token"),
            "accountKey": "english-learning:offline-cache:\(namespace):../../etc"
        ]
        defaults.set(
            try JSONSerialization.data(withJSONObject: tamperedIdentity),
            forKey: "english-learning:offline-cache-identity:\(namespace)"
        )
        let tamperedStore = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        tamperedStore.restore(token: "valid-token")
        XCTAssertFalse(tamperedStore.isBound)

        // 3. 在 blobs/ 下创建指向外部大文件的符号链接，验证扫描跳过软链、读取拒绝软链与穿越条目。
        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        store.activate(username: "alice", token: "alice-token")
        let accountDir = try XCTUnwrap(store.currentAccountDirectoryURL())
        let blobsDir = accountDir.appendingPathComponent("blobs", isDirectory: true)
        try FileManager.default.createDirectory(at: blobsDir, withIntermediateDirectories: true)

        let outsideFile = root.appendingPathComponent("outside-secret.bin")
        try Data(repeating: 0x7A, count: 4096).write(to: outsideFile)
        let symlinkInBlobs = blobsDir.appendingPathComponent("link.bin")
        try FileManager.default.createSymbolicLink(at: symlinkInBlobs, withDestinationURL: outsideFile)

        let now = Date()
        let maliciousManifest = OfflineCacheManifest(
            schemaVersion: OfflineCacheManifest.currentSchemaVersion,
            updatedAt: now,
            lastClearedAt: nil,
            entries: [
                "escape": OfflineCacheEntry(
                    key: "escape",
                    kind: .lessonText,
                    relativePath: "../outside-secret.bin",
                    byteSize: 4096,
                    updatedAt: now,
                    lastAccessedAt: now
                ),
                "symlink": OfflineCacheEntry(
                    key: "symlink",
                    kind: .lessonMedia,
                    relativePath: "blobs/link.bin",
                    byteSize: 4096,
                    updatedAt: now,
                    lastAccessedAt: now
                )
            ]
        )
        let manifestData = try OfflineCacheManifest.makeEncoder().encode(maliciousManifest)
        try manifestData.write(to: accountDir.appendingPathComponent("manifest.json"))

        await store.refresh()
        XCTAssertEqual(store.stats.entryCount, 0)
        XCTAssertEqual(store.stats.missingPayloadCount, 2)
        // 外部 4096 字节绝不能被软链计入当前账号的 payloadBytes。
        XCTAssertEqual(store.stats.payloadBytes, 0)
        XCTAssertEqual(store.stats.totalBytes, Int64(manifestData.count))

        let escapeURL = await store.readPayloadURL(forKey: "escape", generation: store.generation)
        let symlinkURL = await store.readPayloadURL(forKey: "symlink", generation: store.generation)
        XCTAssertNil(escapeURL)
        XCTAssertNil(symlinkURL)
    }

    func testClearCurrentAccountOnlyRemovesActiveAccountAndZerosDiskUsage() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()

        let primaryStore = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        primaryStore.activate(username: "alice", token: "alice-token")
        let aliceDir = try XCTUnwrap(primaryStore.currentAccountDirectoryURL())
        _ = try await primaryStore.saveLesson(Data("alice-data".utf8), lessonId: "l1", generation: primaryStore.generation)

        primaryStore.activate(username: "bob", token: "bob-token")
        let bobDir = try XCTUnwrap(primaryStore.currentAccountDirectoryURL())
        _ = try await primaryStore.saveLesson(Data("bob-data".utf8), lessonId: "l1", generation: primaryStore.generation)

        let otherOriginStore = OfflineCacheStore(defaults: defaults, origin: secondaryOrigin, rootDirectory: root)
        otherOriginStore.activate(username: "alice", token: "alice-other-token")
        let otherOriginDir = try XCTUnwrap(otherOriginStore.currentAccountDirectoryURL())
        _ = try await otherOriginStore.saveLesson(
            Data("other-origin-data".utf8),
            lessonId: "l1",
            generation: otherOriginStore.generation
        )

        // 切回 primaryOrigin 的 alice 并清空当前账号。
        primaryStore.activate(username: "alice", token: "alice-token-2")
        await primaryStore.refresh()
        XCTAssertGreaterThan(primaryStore.stats.totalBytes, 0)

        let cleared = await primaryStore.clearCurrentAccount()
        XCTAssertTrue(cleared)
        XCTAssertEqual(primaryStore.stats.totalBytes, 0)
        XCTAssertEqual(primaryStore.stats.entryCount, 0)
        XCTAssertNotNil(primaryStore.stats.lastClearedAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: aliceDir.path))

        // 验证 bob 与 otherOrigin 的文件完好无损。
        XCTAssertTrue(FileManager.default.fileExists(atPath: bobDir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherOriginDir.path))

        primaryStore.activate(username: "bob", token: "bob-token-2")
        await primaryStore.refresh()
        XCTAssertEqual(primaryStore.stats.entryCount, 1)
        let bobPayload = await primaryStore.loadLesson(lessonId: "l1", generation: primaryStore.generation)
        XCTAssertEqual(bobPayload, Data("bob-data".utf8))

        await otherOriginStore.refresh()
        XCTAssertEqual(otherOriginStore.stats.entryCount, 1)
    }

    func testO2ContractSaveLoadLessonStoreAudioURLAndPinUnpin() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()
        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        store.activate(username: "alice", token: "alice-token")

        // 1. saveLesson + loadLesson(LessonDetail.self)：不修改 LessonModels 即可无损解码真实课文详情模型。
        let lessonJSON = Data("""
        {
          "id": "lesson-42",
          "courseId": "course-1",
          "title": "Thirteen Equals One",
          "version": 3,
          "sentences": [
            { "text": "Our vicar is always raising money.", "translation": "我们的牧师总是在筹款。", "startMs": 0, "endMs": 2400 }
          ],
          "progress": null
        }
        """.utf8)
        let savedLesson = try await store.saveLesson(
            lessonJSON,
            lessonId: "lesson-42",
            title: "Thirteen Equals One",
            contentVersion: 3,
            generation: store.generation
        )
        XCTAssertEqual(savedLesson.kind, .lessonText)
        XCTAssertFalse(savedLesson.pinned)

        let decodedLesson = await store.loadLesson(
            LessonDetail.self,
            lessonId: "lesson-42",
            generation: store.generation
        )
        let lesson = try XCTUnwrap(decodedLesson)
        XCTAssertEqual(lesson.id, "lesson-42")
        XCTAssertEqual(lesson.title, "Thirteen Equals One")
        XCTAssertEqual(lesson.version, 3)
        XCTAssertEqual(lesson.sentences.count, 1)

        // 2. storeAudio(from:) + audioFileURL：复制写入受控 blobs 目录且不删除调用方临时文件。
        let tempAudioURL = root.appendingPathComponent("caller-temp.wav")
        let audioBytes = Data("RIFF----WAVEfmt ".utf8)
        try audioBytes.write(to: tempAudioURL)

        let savedAudio = try await store.storeAudio(
            from: tempAudioURL,
            lessonId: "lesson-42",
            title: "Thirteen Equals One 音频",
            contentVersion: 3,
            generation: store.generation
        )
        XCTAssertEqual(savedAudio.kind, .lessonMedia)
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempAudioURL.path), "storeAudio 不应删除调用方临时文件")

        let cachedAudioURL = await store.audioFileURL(lessonId: "lesson-42", generation: store.generation)
        let audioURL = try XCTUnwrap(cachedAudioURL)
        XCTAssertNotEqual(audioURL.standardizedFileURL, tempAudioURL.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: audioURL), audioBytes)

        // 3. pin(lessonId:) 同时固定该课文的文本和音频，重启恢复后仍保留，且刷新保存不丢失 pin 状态。
        let didPin = try await store.pin(lessonId: "lesson-42", generation: store.generation)
        XCTAssertTrue(didPin)
        XCTAssertEqual(store.stats.pinnedCount, 2)

        _ = try await store.saveLesson(
            lessonJSON,
            lessonId: "lesson-42",
            title: "Thirteen Equals One (Updated)",
            contentVersion: 4,
            generation: store.generation
        )
        XCTAssertEqual(store.stats.pinnedCount, 2, "未显式传 pinned 覆盖更新时应保留原固定状态")

        let restarted = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        restarted.restore(token: "alice-token")
        await restarted.refresh()
        XCTAssertEqual(restarted.stats.pinnedCount, 2)

        let didUnpin = try await restarted.unpin(lessonId: "lesson-42", generation: restarted.generation)
        XCTAssertTrue(didUnpin)
        XCTAssertEqual(restarted.stats.pinnedCount, 0)
    }

    func testRootDirectoryIsExcludedFromBackupAndAPISessionDisablesURLCache() async throws {
        let defaults = try isolatedDefaults()
        let root = try isolatedRootDirectory()
        let store = OfflineCacheStore(defaults: defaults, origin: primaryOrigin, rootDirectory: root)
        store.activate(username: "alice", token: "token")
        _ = try await store.saveLesson(Data("backup-check".utf8), lessonId: "b1", generation: store.generation)

        let values = try store.storageRootDirectoryURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)

        // 防回归确认：生产网络会话必须持续禁用 URLCache，不经系统缓存落盘敏感响应。
        XCTAssertNil(APISession.shared.configuration.urlCache)
    }

    // MARK: - 测试隔离夹具

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "OfflineCacheStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func isolatedRootDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OfflineCacheStoreTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }
}

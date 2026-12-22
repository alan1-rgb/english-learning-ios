import Foundation
import XCTest
@testable import EnglishLearning

/// 验证 O1/O2 预留的账号隔离课文音频缓存存储：
/// 严格核对「账号隔离、只缓存打开过的、清空只清当前账号、损坏/截断自动清理」四项口径。
@MainActor
final class LessonAudioCacheStoreTests: XCTestCase {
    private var rootDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        rootDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LessonAudioCacheStoreTests.\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let rootDirectory = rootDirectory {
            try? FileManager.default.removeItem(at: rootDirectory)
        }
        try super.tearDownWithError()
    }

    func testAccountAndOriginIsolationPreventCrossAccountHits() throws {
        let userA = DiskLessonAudioCacheStore(
            namespace: LessonAccountNamespace(originDigest: "origin-1", accountDigest: "account-a"),
            baseDirectory: rootDirectory
        )
        let userB = DiskLessonAudioCacheStore(
            namespace: LessonAccountNamespace(originDigest: "origin-1", accountDigest: "account-b"),
            baseDirectory: rootDirectory
        )
        let userAOtherOrigin = DiskLessonAudioCacheStore(
            namespace: LessonAccountNamespace(originDigest: "origin-2", accountDigest: "account-a"),
            baseDirectory: rootDirectory
        )

        // 只缓存打开过的：未提交前全部返回 nil。
        XCTAssertNil(userA.cachedFileURL(mediaId: "99", expectedSize: nil, contentType: "audio/mpeg"))

        let payload = Data(repeating: 0xAB, count: 2_048)
        let staging = try makeStagingFile(data: payload)
        let committed = try XCTUnwrap(
            userA.commitCompletedFile(from: staging, mediaId: "99", expectedSize: Int64(payload.count), contentType: "audio/mpeg")
        )
        XCTAssertEqual(committed.pathExtension, "mp3")
        XCTAssertEqual(try Data(contentsOf: committed), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path), "原子提交后原 staging 文件应已移走")

        // 校验已设置不进入 iCloud 备份。
        let values = try committed.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)

        // 账号 A 命中，但同环境账号 B 与不同 origin 的账号 A 均不可见。
        XCTAssertEqual(
            userA.cachedFileURL(mediaId: "99", expectedSize: Int64(payload.count), contentType: "audio/mpeg"),
            committed
        )
        XCTAssertNil(userB.cachedFileURL(mediaId: "99", expectedSize: Int64(payload.count), contentType: "audio/mpeg"))
        XCTAssertNil(userAOtherOrigin.cachedFileURL(mediaId: "99", expectedSize: Int64(payload.count), contentType: "audio/mpeg"))
    }

    func testClearCurrentAccountDeletesOnlyCurrentAccountCache() throws {
        let userA = DiskLessonAudioCacheStore(
            namespace: LessonAccountNamespace(originDigest: "origin-1", accountDigest: "account-a"),
            baseDirectory: rootDirectory
        )
        let userB = DiskLessonAudioCacheStore(
            namespace: LessonAccountNamespace(originDigest: "origin-1", accountDigest: "account-b"),
            baseDirectory: rootDirectory
        )

        let dataA = Data("audio-a".utf8)
        let dataB = Data("audio-b-longer".utf8)
        let committedA = try XCTUnwrap(
            userA.commitCompletedFile(from: try makeStagingFile(data: dataA), mediaId: "101", expectedSize: Int64(dataA.count), contentType: "audio/wav")
        )
        let committedB = try XCTUnwrap(
            userB.commitCompletedFile(from: try makeStagingFile(data: dataB), mediaId: "101", expectedSize: Int64(dataB.count), contentType: "audio/wav")
        )

        try userA.clearCurrentAccount()

        XCTAssertFalse(FileManager.default.fileExists(atPath: committedA.path))
        XCTAssertNil(userA.cachedFileURL(mediaId: "101", expectedSize: Int64(dataA.count), contentType: "audio/wav"))
        // 账号 B 的文件必须完好无损。
        XCTAssertTrue(FileManager.default.fileExists(atPath: committedB.path))
        XCTAssertEqual(
            userB.cachedFileURL(mediaId: "101", expectedSize: Int64(dataB.count), contentType: "audio/wav"),
            committedB
        )
        XCTAssertEqual(try Data(contentsOf: committedB), dataB)
    }

    func testCorruptedOrTruncatedCacheIsRejectedAndCleanedUp() throws {
        let store = DiskLessonAudioCacheStore(
            namespace: LessonAccountNamespace(originDigest: "origin-1", accountDigest: "account-a"),
            baseDirectory: rootDirectory
        )

        // 1. 提交长度不符的截断 staging 文件必须被拒绝，且不会写入缓存目录。
        let truncatedStaging = try makeStagingFile(data: Data(repeating: 0x11, count: 100))
        defer { try? FileManager.default.removeItem(at: truncatedStaging) }
        XCTAssertThrowsError(
            try store.commitCompletedFile(from: truncatedStaging, mediaId: "55", expectedSize: 500, contentType: "audio/mpeg")
        )
        XCTAssertNil(store.cachedFileURL(mediaId: "55", expectedSize: 500, contentType: "audio/mpeg"))

        // 2. 正常落盘后模拟磁盘损坏（字节数与 expectedSize 不符），读取时应自动清理并返回 nil。
        let fullData = Data(repeating: 0x22, count: 512)
        let cached = try XCTUnwrap(
            store.commitCompletedFile(from: try makeStagingFile(data: fullData), mediaId: "55", expectedSize: 512, contentType: "audio/mpeg")
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: cached.path))
        try Data(repeating: 0x22, count: 200).write(to: cached)

        XCTAssertNil(store.cachedFileURL(mediaId: "55", expectedSize: 512, contentType: "audio/mpeg"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cached.path), "检测到截断文件后必须自动清理，防下次误命中")

        // 3. 非法 mediaId（路径穿越/非数字）不得命中或写入。
        for invalidID in ["../55", "0", "-1", "", "55/evil"] {
            XCTAssertNil(store.cachedFileURL(mediaId: invalidID, expectedSize: nil, contentType: "audio/mpeg"))
            let staging = try makeStagingFile(data: fullData)
            defer { try? FileManager.default.removeItem(at: staging) }
            XCTAssertThrowsError(
                try store.commitCompletedFile(from: staging, mediaId: invalidID, expectedSize: nil, contentType: "audio/mpeg")
            )
        }
    }

    func testDuplicateCommitPreservesExistingValidFileAndRemovesExtraStaging() throws {
        let store = DiskLessonAudioCacheStore(
            namespace: LessonAccountNamespace(originDigest: "origin-1", accountDigest: "account-a"),
            baseDirectory: rootDirectory
        )
        let payload = Data(repeating: 0x33, count: 1_024)
        let first = try XCTUnwrap(
            store.commitCompletedFile(from: try makeStagingFile(data: payload), mediaId: "77", expectedSize: 1_024, contentType: "audio/mpeg")
        )
        let secondStaging = try makeStagingFile(data: payload)
        let second = try XCTUnwrap(
            store.commitCompletedFile(from: secondStaging, mediaId: "77", expectedSize: 1_024, contentType: "audio/mpeg")
        )
        XCTAssertEqual(first, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondStaging.path), "重复提交的多余 staging 文件应被自动清理")
        XCTAssertEqual(try Data(contentsOf: first), payload)
    }

    func testNoOpCacheNeverPersistsAndAuthSessionExposesAccountNamespace() async throws {
        let noop = NoOpLessonAudioCacheStore()
        let staging = try makeStagingFile(data: Data([1, 2, 3, 4]))
        defer { try? FileManager.default.removeItem(at: staging) }
        XCTAssertNil(noop.cachedFileURL(mediaId: "9", expectedSize: 4, contentType: "audio/mpeg"))
        XCTAssertNil(try noop.commitCompletedFile(from: staging, mediaId: "9", expectedSize: 4, contentType: "audio/mpeg"))
        try noop.clearCurrentAccount()

        // 验证 AuthSession 在登录、切换账号、退出登录时正确联动同源命名空间。
        let suite = "LessonAudioCacheStoreTests.auth.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tokenStore = InMemoryTokenStore()
        // 43 位合法 Base64URL 令牌，满足 AuthService.login 的格式校验约束。
        let validToken = String(repeating: "a", count: 43)
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/auth/token-login" {
                return MockHTTPResponse(chunks: [Data(#"{"token":"\#(validToken)","tokenType":"Bearer","expiresAt":"2027-01-01T00:00:00Z"}"#.utf8)])
            }
            return MockHTTPResponse(statusCode: 204)
        }
        defer { withExtendedLifetime(harness) {} }
        let client = APIClient(
            tokenStore: tokenStore,
            session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent()
        )
        let history = LessonHistoryStore(defaults: defaults, origin: "https://example.test")
        let prefs = TTSReadingPreferences(defaults: defaults, origin: "https://example.test")
        let session = AuthSession(
            tokenStore: tokenStore,
            service: AuthService(client: client),
            sessionContext: SessionContext(),
            readingPreferences: prefs,
            lessonHistory: history
        )
        await session.restore()
        XCTAssertNil(session.accountNamespace)
        XCTAssertTrue(session.makeLessonAudioCacheStore(baseDirectory: rootDirectory) is NoOpLessonAudioCacheStore)

        await session.login(username: "alice", password: "secret")
        let aliceNS = try XCTUnwrap(session.accountNamespace)
        XCTAssertTrue(session.makeLessonAudioCacheStore(baseDirectory: rootDirectory) is DiskLessonAudioCacheStore)

        await session.logout()
        XCTAssertNil(session.accountNamespace)
        XCTAssertTrue(session.makeLessonAudioCacheStore(baseDirectory: rootDirectory) is NoOpLessonAudioCacheStore)

        await session.login(username: "bob", password: "secret")
        let bobNS = try XCTUnwrap(session.accountNamespace)
        XCTAssertEqual(aliceNS.originDigest, bobNS.originDigest)
        XCTAssertNotEqual(aliceNS.accountDigest, bobNS.accountDigest)
    }

    private func makeStagingFile(data: Data) throws -> URL {
        let url = rootDirectory.appendingPathComponent("staging-\(UUID().uuidString).part")
        try data.write(to: url)
        return url
    }
}

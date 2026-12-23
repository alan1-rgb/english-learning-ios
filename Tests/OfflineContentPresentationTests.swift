import Foundation
import XCTest
@testable import EnglishLearning

/// 离线内容页纯逻辑呈现模型测试：
/// 覆盖未绑定态、空缓存态、多分类条目态、损坏清单、孤儿文件、缺失载荷及确定性字节格式化。
final class OfflineContentPresentationTests: XCTestCase {
    func testFormatBytesProducesDeterministicStringsAcrossRanges() {
        XCTAssertEqual(OfflineContentPresentation.formatBytes(-10), "0 B")
        XCTAssertEqual(OfflineContentPresentation.formatBytes(0), "0 B")
        XCTAssertEqual(OfflineContentPresentation.formatBytes(512), "512 B")
        XCTAssertEqual(OfflineContentPresentation.formatBytes(1024), "1.0 KB")
        XCTAssertEqual(OfflineContentPresentation.formatBytes(1536), "1.5 KB")
        XCTAssertEqual(OfflineContentPresentation.formatBytes(1024 * 1024), "1.0 MB")
        XCTAssertEqual(OfflineContentPresentation.formatBytes(2_621_440), "2.5 MB")
        XCTAssertEqual(OfflineContentPresentation.formatBytes(1024 * 1024 * 1024), "1.00 GB")
    }

    func testUnboundStateDisablesRefreshAndClearAndExplainsUnboundStatus() {
        let presentation = OfflineContentPresentation(
            isBound: false,
            isWorking: false,
            manifest: .empty,
            stats: .empty,
            isManifestCorrupted: false,
            errorMessage: nil
        )

        XCTAssertFalse(presentation.isBound)
        XCTAssertFalse(presentation.canRefresh)
        XCTAssertFalse(presentation.canClear)
        XCTAssertEqual(presentation.totalSizeText, "0 B")
        XCTAssertEqual(presentation.entryCountText, "0 项")
        XCTAssertTrue(presentation.entries.isEmpty)
        XCTAssertTrue(presentation.kindSummaries.isEmpty)
        XCTAssertNil(presentation.statusNotice)
        XCTAssertTrue(presentation.emptyStateTitle.contains("尚未启用"))
    }

    func testBoundEmptyStateReportsZeroItemsAndDisablesClear() {
        let presentation = OfflineContentPresentation(
            isBound: true,
            isWorking: false,
            manifest: .empty,
            stats: .empty,
            isManifestCorrupted: false,
            errorMessage: nil
        )

        XCTAssertTrue(presentation.isBound)
        XCTAssertTrue(presentation.canRefresh)
        XCTAssertFalse(presentation.canClear)
        XCTAssertEqual(presentation.totalSizeText, "0 B")
        XCTAssertEqual(presentation.entryCountText, "0 项")
        XCTAssertNil(presentation.pinnedCountText)
        XCTAssertEqual(presentation.emptyStateTitle, "暂无已缓存内容")
        XCTAssertTrue(presentation.emptyStateMessage.contains("不包含最近浏览历史"))
    }

    func testPopulatedStateBuildsOrderedKindSummariesAndEnablesClear() {
        let older = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = Date(timeIntervalSince1970: 1_700_003_600)
        let textEntry = OfflineCacheEntry(
            key: "lesson:1",
            kind: .lessonText,
            relativePath: "blobs/a.json",
            byteSize: 2048,
            title: "Lesson 1",
            pinned: true,
            updatedAt: older,
            lastAccessedAt: older
        )
        let audioEntry = OfflineCacheEntry(
            key: "lesson-media:1",
            kind: .lessonMedia,
            relativePath: "blobs/b.mp3",
            byteSize: 1024 * 1024,
            title: "Lesson 1 Audio",
            pinned: false,
            updatedAt: newer,
            lastAccessedAt: newer
        )
        let manifest = OfflineCacheManifest(
            schemaVersion: OfflineCacheManifest.currentSchemaVersion,
            updatedAt: newer,
            lastClearedAt: nil,
            entries: [textEntry.key: textEntry, audioEntry.key: audioEntry]
        )
        let stats = OfflineStorageStats(
            totalBytes: 2048 + 1024 * 1024 + 512,
            payloadBytes: 2048 + 1024 * 1024,
            manifestBytes: 512,
            entryCount: 2,
            pinnedCount: 1,
            countsByKind: [.lessonText: 1, .lessonMedia: 1],
            bytesByKind: [.lessonText: 2048, .lessonMedia: 1024 * 1024],
            orphanFileCount: 0,
            missingPayloadCount: 0,
            lastUpdatedAt: newer,
            lastClearedAt: nil
        )

        let presentation = OfflineContentPresentation(
            isBound: true,
            isWorking: false,
            manifest: manifest,
            stats: stats,
            isManifestCorrupted: false,
            errorMessage: nil,
            timeZone: TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        )

        XCTAssertTrue(presentation.canClear)
        XCTAssertEqual(presentation.entryCountText, "2 项")
        XCTAssertEqual(presentation.pinnedCountText, "已固定 1 项")
        XCTAssertEqual(presentation.entries.map(\.key), ["lesson-media:1", "lesson:1"])
        XCTAssertEqual(presentation.kindSummaries.map(\.kind), [.lessonText, .lessonMedia])
        XCTAssertEqual(presentation.kindSummaries.map(\.sizeText), ["2.0 KB", "1.0 MB"])
        XCTAssertNotNil(presentation.lastUpdatedText)
        XCTAssertNil(presentation.statusNotice)
    }

    func testCorruptedOrOrphanOrWorkingStatesUpdateNoticeAndActionAvailability() {
        // 损坏清单允许用户清空修复。
        let corrupted = OfflineContentPresentation(
            isBound: true,
            isWorking: false,
            manifest: .empty,
            stats: .empty,
            isManifestCorrupted: true,
            errorMessage: nil
        )
        XCTAssertTrue(corrupted.canClear)
        XCTAssertTrue(corrupted.statusNotice?.contains("已损坏") == true)

        // 存在孤儿文件时即使有效条目为 0，也允许清空释放空间。
        let orphanStats = OfflineStorageStats(
            totalBytes: 512,
            payloadBytes: 512,
            manifestBytes: 0,
            entryCount: 0,
            pinnedCount: 0,
            countsByKind: [:],
            bytesByKind: [:],
            orphanFileCount: 2,
            missingPayloadCount: 0,
            lastUpdatedAt: nil,
            lastClearedAt: nil
        )
        let withOrphans = OfflineContentPresentation(
            isBound: true,
            isWorking: false,
            manifest: .empty,
            stats: orphanStats,
            isManifestCorrupted: false,
            errorMessage: nil
        )
        XCTAssertTrue(withOrphans.canClear)
        XCTAssertTrue(withOrphans.statusNotice?.contains("2 个未登记") == true)

        // 正在工作时禁用刷新与清空按钮防重入。
        let working = OfflineContentPresentation(
            isBound: true,
            isWorking: true,
            manifest: .empty,
            stats: orphanStats,
            isManifestCorrupted: false,
            errorMessage: nil
        )
        XCTAssertFalse(working.canRefresh)
        XCTAssertFalse(working.canClear)
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 覆盖本机崩溃日志存储（CrashLogStore）的核心能力：
/// 1. 写入落盘与按时间倒序枚举；
/// 2. 超过 10 份上限时自动轮转清理最旧文件；
/// 3. 合并导出 `.txt` 文件内容完整可读且包含脱敏路由面包屑；
/// 4. 清空日志后列表与导出链接同步归零；
/// 5. 路由面包屑环形容量上限（20 条）与敏感字段脱敏防护。
final class CrashLogStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // 每个测试使用独立临时目录，确保不触碰真实 App 的 Application Support/CrashLogs。
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CrashLogStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testWriteListRotationExportAndClear() throws {
        let store = CrashLogStore(directory: tempDirectory, maxReports: 10)
        XCTAssertTrue(store.listReports().isEmpty)
        XCTAssertNil(store.combinedExportURL(), "无日志时不应生成空的导出文件")

        store.recordBreadcrumb("tab:home")
        store.recordBreadcrumb("push:speaking")
        store.recordBreadcrumb("reset:home")

        // 连续写入 12 份不同时间戳的日志，验证自动轮转只保留最新的 10 份。
        // 使用固定两位序号（00~11），避免 "report-index-1" 被 "report-index-10"/"11" 误命中。
        let baseDate = Date(timeIntervalSince1970: 1_766_300_000)
        for index in 0..<12 {
            let date = baseDate.addingTimeInterval(TimeInterval(index * 60))
            let marker = String(format: "report-index-%02d", index)
            let writtenURL = store.writeReport(
                title: "Test Crash #\(index)",
                body: "Marker: \(marker)",
                date: date
            )
            XCTAssertNotNil(writtenURL)
        }

        let reports = store.listReports()
        XCTAssertEqual(reports.count, 10, "轮转后最多保留 10 份最新崩溃日志")
        XCTAssertTrue(reports.allSatisfy { $0.fileName.hasPrefix("crash-") && $0.fileName.hasSuffix(".log") })

        // 验证最新一份（index 11）排在最前，最旧两份（index 00 与 01）已被淘汰。
        let latestContent = try String(contentsOf: XCTUnwrap(reports.first?.url), encoding: .utf8)
        XCTAssertTrue(latestContent.contains("report-index-11"))
        XCTAssertTrue(latestContent.contains("push:speaking"))
        XCTAssertTrue(latestContent.contains("reset:home"))

        // 验证合并导出文件存在、可读、包含最新报告且不含已淘汰的旧报告。
        let exportURL = try XCTUnwrap(store.combinedExportURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportURL.path))
        let exportedText = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertTrue(exportedText.contains("ReportCount: 10"))
        XCTAssertTrue(exportedText.contains("report-index-11"))
        XCTAssertTrue(exportedText.contains("report-index-02"))
        XCTAssertFalse(exportedText.contains("report-index-00"))
        XCTAssertFalse(exportedText.contains("report-index-01"))

        // 验证清空后所有日志与导出链接一并清理。
        store.clearAll()
        XCTAssertTrue(store.listReports().isEmpty)
        XCTAssertNil(store.combinedExportURL())
        XCTAssertFalse(FileManager.default.fileExists(atPath: exportURL.path))
    }

    func testBreadcrumbsEnforceRingBufferLimitAndRedactSensitiveStrings() throws {
        let store = CrashLogStore(directory: tempDirectory, maxReports: 10, maxBreadcrumbs: 20)

        // 写入包含敏感关键词、邮箱或换行的内容，验证全部被脱敏处理。
        store.recordBreadcrumb("Authorization: Bearer secret-jwt-value")
        store.recordBreadcrumb("token=abc123456")
        store.recordBreadcrumb("user@example.com")
        store.recordBreadcrumb("password: my-real-password")

        // 再写入 25 条合法纯路由标识，验证环形缓冲区仅保留最近 20 条。
        for index in 1...25 {
            store.recordBreadcrumb("push:route-\(index)")
        }

        let trail = store.currentBreadcrumbs()
        XCTAssertEqual(trail.count, 20, "面包屑环形缓冲区最多保留 20 条")
        XCTAssertTrue(trail.first?.contains("push:route-6") == true)
        XCTAssertTrue(trail.last?.contains("push:route-25") == true)

        // 单独验证脱敏函数对敏感内容和超长字符串的防护。
        XCTAssertEqual(CrashLogStore.sanitizeBreadcrumb("Bearer my-token"), "[redacted]")
        XCTAssertEqual(CrashLogStore.sanitizeBreadcrumb("password=123"), "[redacted]")
        XCTAssertEqual(CrashLogStore.sanitizeBreadcrumb("alice@example.com"), "[redacted]")
        XCTAssertEqual(CrashLogStore.sanitizeBreadcrumb("  tab:home \n "), "tab:home")
        XCTAssertEqual(CrashLogStore.sanitizeBreadcrumb(String(repeating: "a", count: 100)).count, 64)

        // 将含敏感输入的面包屑写入报告，确认报告文件中绝不出现敏感明文。
        let redactedStore = CrashLogStore(directory: tempDirectory, maxReports: 10)
        redactedStore.recordBreadcrumb("Bearer super-secret-token")
        redactedStore.recordBreadcrumb("tab:home")
        let reportURL = try XCTUnwrap(redactedStore.writeReport(title: "RedactionCheck", body: "ok"))
        let content = try String(contentsOf: reportURL, encoding: .utf8)
        XCTAssertFalse(content.contains("super-secret-token"))
        XCTAssertTrue(content.contains("[redacted]"))
        XCTAssertTrue(content.contains("tab:home"))
    }
}

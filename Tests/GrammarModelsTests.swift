import Foundation
import XCTest
@testable import EnglishLearning

/// 纯展示计算不需要网络；用服务器形状的 JSON 构造 DTO，避免测试自行重写生产排序逻辑。
final class GrammarModelsTests: XCTestCase {
    func testGroupingPreservesFirstCategoryAndWithinCategoryOrderAndMergesOnlyByPointID() throws {
        // 先固定 JSON 数组的元素类型，再单独解码，避免字面量与泛型返回类型一起推断。
        let pointFixtures: [[String: Any]] = [
            grammarPointSummary("3", category: "时态", title: "相同标题"),
            grammarPointSummary("1", category: "从句", title: "相同标题"),
            grammarPointSummary("2", category: "时态", title: "后出现的时态"),
            grammarPointSummary("4", category: "语态")
        ]
        let points: [GrammarPointSummary] = try grammarDecode([GrammarPointSummary].self, pointFixtures)
        let summaryFixtures: [[String: Any]] = [
            grammarSummary("2", first: 3, correct: 2), grammarSummary("1"),
            grammarSummary("999", first: 10, correct: 10)
        ]
        let summaries: [GrammarSummary] = try grammarDecode([GrammarSummary].self, summaryFixtures)
        let groups = GrammarCategory.group(points: points, summaries: summaries)
        XCTAssertEqual(groups.map(\.name), ["时态", "从句", "语态"])
        XCTAssertEqual(groups.map(\.id), ["时态", "从句", "语态"])
        // 每组先返回明确的字符串数组，避免嵌套 map 和二维预期数组共同参与 XCTest 泛型推断。
        let groupedPointIDs: [[String]] = groups.map { (group: GrammarCategory) -> [String] in
            group.points.map(\GrammarPointRow.id)
        }
        XCTAssertEqual(groupedPointIDs, [["3", "2"], ["1"], ["4"]])
        XCTAssertEqual(groups[0].points[0].point.title, "相同标题")
        XCTAssertNil(groups[0].points[0].summary, "相同标题不代表同一个语法点")
        XCTAssertEqual(groups[0].points[1].summary?.pointId, "2")
        XCTAssertEqual(groups[0].points[1].point.category, "时态", "汇总中的旧类别不能重排目录")
        XCTAssertEqual(groups[0].points[1].point.title, "后出现的时态")
        XCTAssertEqual(groups[0].points[1].firstRateText, "2/3（67%）")
        XCTAssertEqual(groups[1].points[0].firstRateText, "未作答")
        XCTAssertEqual(groups[2].points[0].firstRateText, "暂无统计")
    }

    func testZeroDenominatorsDifferFromMissingSummaryAndRealZeroPercent() throws {
        let point = try grammarDecode(GrammarPointSummary.self, grammarPointSummary())
        let empty = try grammarDecode(GrammarSummary.self, grammarSummary())
        let wrong = try grammarDecode(GrammarSummary.self, grammarSummary(first: 4, correct: 0, retries: 3, retryCorrect: 1))
        let missingRow = GrammarPointRow(point: point, summary: nil)
        XCTAssertEqual(missingRow.firstRateText, "暂无统计")
        XCTAssertEqual(missingRow.retryRateText, "暂无统计")
        let emptyRow = GrammarPointRow(point: point, summary: empty)
        XCTAssertEqual(emptyRow.firstRateText, "未作答")
        XCTAssertEqual(emptyRow.retryRateText, "未作答")
        XCTAssertEqual(wrong.firstRateText, "0/4（0%）")
        XCTAssertEqual(wrong.retryRateText, "1/3（33%）")
        XCTAssertTrue(GrammarCategory.group(points: [], summaries: [empty]).isEmpty)
    }

    func testHistoryDeduplicatesBeforeKeepingNewestTwentyAndPreservesServerFirstAttemptsAcrossVersions() throws {
        // 每条记录都在同一秒，用不同长度的十进制 ID 验证 10 应排在 9 前面。
        // 将重复项放在前面：如果实现先截取 20 条再去重，会错误地只剩很少的历史。
        // 先声明数组元素是 JSON 字典，再逐条准备记录，避免 map 同时推断整数、字符串和 Any。
        // ID、版本分界与首答标记都沿用原数据；这里只把一个大表达式拆成独立的类型检查步骤。
        var fixtures: [[String: Any]] = []
        for id in 1...25 {
            let attemptId: String = String(id)
            let version: Int = id <= 12 ? 1 : 2
            let firstAttempt: Bool = id == 8 || id == 14
            let fixture: [String: Any] = grammarAttempt(attemptId, version: version, first: firstAttempt)
            fixtures.append(fixture)
        }
        let duplicates: [[String: Any]] = Array(repeating: fixtures[24], count: 25)
        let history: [[String: Any]] = duplicates + fixtures
        let attempts: [GrammarAttempt] = try grammarDecode([GrammarAttempt].self, history)
        let recent: [GrammarAttempt] = GrammarHistory.recent(attempts)
        // 先取得有明确类型的 ID 和首答数组，让 XCTest 只比较结果，不再推断整条调用链。
        let recentIDs: [String] = recent.map(\GrammarAttempt.id)
        let expectedIDs: [String] = (6...25).reversed().map { (id: Int) -> String in String(id) }
        let uniqueIDs: Set<String> = Set(recentIDs)
        let firstAttempts: [GrammarAttempt] = recent.filter(\GrammarAttempt.firstAttempt)
        let firstAttemptIDs: [String] = firstAttempts.map(\GrammarAttempt.id)
        XCTAssertEqual(recent.count, 20)
        XCTAssertEqual(recentIDs, expectedIDs)
        XCTAssertEqual(uniqueIDs.count, 20)
        XCTAssertEqual(firstAttemptIDs, ["14", "8"])
        XCTAssertEqual(recent.first(where: { $0.id == "14" })?.exerciseVersion, 2)
        XCTAssertEqual(recent.first(where: { $0.id == "8" })?.exerciseVersion, 1)
        XCTAssertEqual(recent.first?.attemptText, "重试", "不能把最新记录自行标为首答")
    }

    func testHistorySortsRealInstantsWithFractionalSecondsTimeZonesAndInvalidDateLast() throws {
        // 时间夹具数组与解码、排序、取 ID 分开，减少单个表达式中的泛型和字面量推断。
        let fixtures: [[String: Any]] = [
            grammarAttempt("9", createdAt: "2026-12-06T11:00:00+02:00"),
            grammarAttempt("10", createdAt: "2026-12-06T10:00:00Z"),
            grammarAttempt("11", createdAt: "2026-12-06T10:00:00.250Z"),
            grammarAttempt("999", createdAt: "not-a-date"),
            grammarAttempt("9223372036854775807", createdAt: "2026-12-06T10:00:00Z"),
            grammarAttempt("9223372036854775806", createdAt: "2026-12-06T10:00:00Z")
        ]
        let attempts: [GrammarAttempt] = try grammarDecode([GrammarAttempt].self, fixtures)
        let recent: [GrammarAttempt] = GrammarHistory.recent(attempts)
        let recentIDs: [String] = recent.map(\GrammarAttempt.id)
        XCTAssertEqual(recentIDs, [
            "11", "9223372036854775807", "9223372036854775806", "10", "9", "999"
        ])
        let whole = try XCTUnwrap(attempts[1].date)
        let fractional = try XCTUnwrap(attempts[2].date)
        XCTAssertEqual(fractional.timeIntervalSince(whole), 0.25, accuracy: 0.001)
        XCTAssertNil(attempts[3].date)
    }

    func testDuplicateAttemptKeepsFirstAuthoritativeRecordAndEmptyHistoryStaysEmpty() throws {
        let attempts = try grammarDecode([GrammarAttempt].self, [
            grammarAttempt("301", version: 2, answer: "fresh", correct: false, first: false),
            grammarAttempt("301", version: 1, answer: "stale", correct: true, first: true)
        ])
        let recent = GrammarHistory.recent(attempts)
        XCTAssertEqual(recent.count, 1)
        XCTAssertEqual(recent.first?.answer, "fresh")
        XCTAssertEqual(recent.first?.exerciseVersion, 2)
        XCTAssertEqual(recent.first?.correct, false)
        XCTAssertEqual(recent.first?.firstAttempt, false)
        XCTAssertTrue(GrammarHistory.recent([]).isEmpty)
    }
}

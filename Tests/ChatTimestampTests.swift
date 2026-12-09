import XCTest
@testable import EnglishLearning

/// 固定“现在”和本地时区，确保 CI 在不同时区、不同日期运行时仍检查同一套时间规则。
final class ChatTimestampTests: XCTestCase {
    private func calendar(_ zone: String = "Asia/Shanghai") -> Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: zone)!
        return value
    }

    private var now: Date { ChatTimestamp.date("2026-12-09T04:00:00Z")! }

    func testTodayOnlyShowsLocalHoursAndMinutes() {
        XCTAssertEqual(ChatTimestamp.text("2026-12-09T01:02:03Z", now: now, calendar: calendar()), "09:02")
    }

    func testYesterdayShowsPrefix() {
        XCTAssertEqual(ChatTimestamp.text("2026-12-08T01:02:03Z", now: now, calendar: calendar()), "昨天 09:02")
    }

    func testEarlierThisYearShowsMonthAndDay() {
        XCTAssertEqual(ChatTimestamp.text("2026-02-03T01:02:03Z", now: now, calendar: calendar()), "02-03 09:02")
    }

    func testDifferentYearShowsFullDate() {
        XCTAssertEqual(ChatTimestamp.text("2025-12-09T01:02:03Z", now: now, calendar: calendar()), "2025-12-09 09:02")
    }

    func testExpandedShowsSecondsAndCollapsingRestoresCompactText() {
        let stamp = "2026-12-09T01:02:03.456Z"
        XCTAssertEqual(ChatTimestamp.text(stamp, now: now, expanded: true, calendar: calendar()), "2026-12-09 09:02:03")
        XCTAssertEqual(ChatTimestamp.text(stamp, now: now, expanded: false, calendar: calendar()), "09:02")
    }

    func testYesterdayWinsOverCrossYearFormat() throws {
        let newYear = try XCTUnwrap(ChatTimestamp.date("2027-01-01T04:00:00Z"))
        XCTAssertEqual(ChatTimestamp.text("2026-12-31T01:02:03Z", now: newYear, calendar: calendar()), "昨天 09:02")
    }

    func testLocalDayBoundaryUsesTimeZoneRatherThanUTCDate() {
        XCTAssertEqual(ChatTimestamp.text("2026-12-08T16:05:00Z", now: now, calendar: calendar()), "00:05")
        XCTAssertEqual(ChatTimestamp.text("2026-12-08T15:59:00Z", now: now, calendar: calendar()), "昨天 23:59")
    }

    func testDaylightSavingTransitionUsesCalendarDay() throws {
        // 纽约 3 月 8 日进入夏令时，当地 3 月 9 日零点往前 24 小时仍会落到 3 月 7 日。
        // 日历减一天应正确识别 3 月 8 日为昨天。
        let today = try XCTUnwrap(ChatTimestamp.date("2026-03-09T04:30:00Z"))
        XCTAssertEqual(ChatTimestamp.text("2026-03-08T05:15:00Z", now: today,
                                          calendar: calendar("America/New_York")), "昨天 00:15")
    }

    func testEquivalentOffsetsFormatIdentically() {
        let utc = ChatTimestamp.text("2026-12-09T01:02:03Z", now: now, expanded: true, calendar: calendar())
        let local = ChatTimestamp.text("2026-12-09T09:02:03+08:00", now: now, expanded: true, calendar: calendar())
        XCTAssertEqual(utc, local)
    }

    func testInvalidValueIsNeverReplacedWithInventedTime() {
        XCTAssertEqual(ChatTimestamp.text("not-a-time", now: now, calendar: calendar()), "not-a-time")
        XCTAssertEqual(ChatTimestamp.text("", now: now, expanded: true, calendar: calendar()), "")
    }
}

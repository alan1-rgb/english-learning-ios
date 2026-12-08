import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class LessonCatalogPaginationTests: XCTestCase {
    func testSearchReachesMatchingLessonAfterEmptyPage() async {
        var requested: [String?] = []
        let model = CursorListModel<LessonSummary>(failureMessage: "失败") { cursor in
            requested.append(cursor)
            switch cursor {
            case nil: return ContentPage(items: [self.lesson("1", title: "Other")], nextAfterId: "2")
            case "2": return ContentPage(items: [], nextAfterId: "3")
            default: return ContentPage(items: [self.lesson("3", title: "Target")], nextAfterId: nil)
            }
        }
        await model.loadIfNeeded()
        await model.loadRemainingPages()
        let result = LessonCatalogFilter.lessons(model.items, courseTitle: "课程", query: "target",
                                                filter: .all, history: [])
        XCTAssertEqual(result.map(\.id), ["3"], "前页无匹配和空页都不能提前终止搜索")
        XCTAssertEqual(requested, [nil, "2", "3"])
    }

    func testFailedPageStopsUntilExplicitRetryThenContinues() async {
        var requested: [String?] = []
        let model = CursorListModel<LessonCourse>(failureMessage: "失败") { cursor in
            requested.append(cursor)
            if requested.count == 2 { throw URLError(.timedOut) }
            return ContentPage(items: [LessonCourse(id: cursor ?? "1", title: "课程", description: "")],
                               nextAfterId: cursor == nil ? "2" : (cursor == "2" ? "3" : nil))
        }
        await model.loadIfNeeded()
        await model.loadRemainingPages()
        await model.loadRemainingPages()
        XCTAssertEqual(requested, [nil, "2"])
        XCTAssertEqual(model.items.map(\.id), ["1"])
        await model.retry()
        await model.loadRemainingPages()
        XCTAssertEqual(requested, [nil, "2", "2", "3"])
        XCTAssertEqual(model.items.map(\.id), ["1", "2", "3"])
    }

    func testMultiCursorCycleTerminatesAndRefreshStartsNewTraversal() async {
        var calls = 0
        let model = CursorListModel<LessonCourse>(failureMessage: "失败") { cursor in
            calls += 1
            // 防御循环分页：1 → 2 → 1，最后一次不能再次请求游标 1。
            return ContentPage(items: [], nextAfterId: cursor == "1" ? "2" : "1")
        }
        await model.loadIfNeeded()
        await model.loadRemainingPages()
        XCTAssertEqual(calls, 3)
        XCTAssertNil(model.nextAfterId)
        await model.refresh()
        await model.loadRemainingPages()
        XCTAssertEqual(calls, 6, "刷新应清除上次遍历的游标记录")
    }

    func testCancellationWithoutTaskCancellationDoesNotSpin() async {
        var calls = 0
        let model = CursorListModel<LessonCourse>(failureMessage: "失败") { cursor in
            calls += 1
            if cursor != nil { throw CancellationError() }
            return ContentPage(items: [], nextAfterId: "2")
        }
        await model.loadIfNeeded()
        await model.loadRemainingPages()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(model.nextAfterId, "2", "取消保留游标，下一次显式进入仍能重试")
        XCTAssertNil(model.errorMessage)
    }

    func testHomePreviewStopsAfterThreeCourses() async {
        var calls = 0
        let model = CursorListModel<LessonCourse>(failureMessage: "失败") { _ in
            calls += 1
            return ContentPage(items: [LessonCourse(id: String(calls), title: "课程", description: "")],
                               nextAfterId: String(calls + 1))
        }
        await model.loadIfNeeded()
        await model.loadRemainingPages(untilCount: 3)
        XCTAssertEqual(model.items.count, 3)
        XCTAssertEqual(calls, 3, "首页不应为了前三门课程读取整个目录")
        XCTAssertEqual(model.nextAfterId, "4")
    }

    func testHomePreviewStopsWhenOldSessionCancelsWithoutAdvancingCursor() async {
        var calls = 0
        let model = CursorListModel<LessonCourse>(failureMessage: "失败") { cursor in
            calls += 1
            if cursor != nil { throw CancellationError() }
            return ContentPage(items: [LessonCourse(id: "1", title: "课程", description: "")], nextAfterId: "2")
        }
        await model.loadIfNeeded()
        // 独立 Task 未被取消，但旧账号服务拒绝继续请求；首页补页必须在这里结束。
        await model.loadRemainingPages(untilCount: 3)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(model.nextAfterId, "2")
        XCTAssertEqual(model.items.count, 1)
    }

    private func lesson(_ id: String, title: String) -> LessonSummary {
        LessonSummary(id: id, courseId: "7", title: title, currentVersion: 1, updatedAt: "2026-12-08T00:00:00Z")
    }
}

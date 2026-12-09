import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class LessonCatalogSearchTests: XCTestCase {
    func testSearchTraversesEveryCourseAndLessonPageIncludingEmptyAndOverlappingPages() async {
        var courseRequests: [String?] = []
        var lessonRequests: [String] = []
        let model = LessonCatalogSearchModel(fetchCourses: { cursor in
            courseRequests.append(cursor)
            switch cursor {
            case nil: return ContentPage(items: [self.course("1")], nextAfterId: "20")
            case "20": return ContentPage(items: [], nextAfterId: "30")
            default: return ContentPage(items: [self.course("1"), self.course("2", title: "Travel")], nextAfterId: nil)
            }
        }, fetchLessons: { courseId, cursor in
            lessonRequests.append("\(courseId):\(cursor ?? "first")")
            if courseId == "1" { return ContentPage(items: [], nextAfterId: nil) }
            switch cursor {
            case nil:
                return ContentPage(items: [self.lesson("a", courseId: "2", title: "Other")], nextAfterId: "50")
            case "50": return ContentPage(items: [], nextAfterId: "60")
            default:
                return ContentPage(items: [self.lesson("a", courseId: "2", title: "Other"),
                                           self.lesson("b", courseId: "2", title: "Coffee / 咖啡", completed: true)],
                                   nextAfterId: nil)
            }
        })
        model.start()
        await model.waitForCurrentLoad()
        XCTAssertEqual(courseRequests, [nil, "20", "30"])
        XCTAssertEqual(lessonRequests, ["1:first", "2:first", "2:50", "2:60"])
        XCTAssertEqual(model.courses.map(\.id), ["1", "2"])
        XCTAssertEqual(model.results.map { $0.lesson.id }, ["a", "b"])
        let result = model.matchingResults(query: " COFFEE ", filter: .all, history: [])
        XCTAssertEqual(result.map { $0.lesson.id }, ["b"])
        XCTAssertEqual(result.first?.number, 2, "过滤后仍保留完整目录的序号")
        XCTAssertEqual(result.first?.course.id, "2", "直达课文需要保留正确的父课程")
        XCTAssertTrue(model.isComplete)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        // 改词只过滤已加载的目录，不重发请求；父课程名命中也必须与课文完成条件取交集。
        XCTAssertEqual(model.matchingResults(query: "TRAVEL", filter: .completed, history: []).map { $0.lesson.id }, ["b"])
        XCTAssertEqual(model.matchingResults(query: "咖啡", filter: .all, history: []).count, 1)
        XCTAssertTrue(model.matchingResults(query: "Travel", filter: .opened, history: []).isEmpty)
        XCTAssertEqual(lessonRequests.count, 4)
    }

    func testFailedLessonPageRetainsResultsAndRetryResumesWithoutRefetchingSuccessfulPages() async {
        var courseCalls = 0
        var requests: [String] = []
        var shouldFail = true
        let model = LessonCatalogSearchModel(fetchCourses: { _ in
            courseCalls += 1
            return ContentPage(items: [self.course("1"), self.course("2")], nextAfterId: nil)
        }, fetchLessons: { id, cursor in
            requests.append("\(id):\(cursor ?? "first")")
            if id == "1", cursor == "20", shouldFail {
                shouldFail = false
                throw URLError(.timedOut)
            }
            return ContentPage(items: [self.lesson(cursor ?? id, courseId: id)],
                               nextAfterId: id == "1" && cursor == nil ? "20" : nil)
        })
        model.start()
        await model.waitForCurrentLoad()
        XCTAssertEqual(model.results.map { $0.lesson.id }, ["1"])
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isComplete, "失败时不能误报搜索完整或没有结果")
        XCTAssertEqual(requests, ["1:first", "1:20"])
        model.retry()
        await model.waitForCurrentLoad()
        XCTAssertEqual(courseCalls, 1)
        XCTAssertEqual(requests, ["1:first", "1:20", "1:20", "2:first"])
        XCTAssertEqual(model.results.map { $0.lesson.id }, ["1", "20", "2"])
        XCTAssertTrue(model.isComplete)
        XCTAssertNil(model.errorMessage)
        model.retry()
        XCTAssertEqual(requests.count, 4, "成功后多点重试不得再请求")
    }

    func testCourseFirstAndLaterPageErrorsRequireExplicitRetry() async {
        // nil 代表首页；显式声明可选数组，让后页和首页走同一套恢复断言。
        let failingCursors: [String?] = [nil, "20"]
        for failingCursor in failingCursors {
            var requests: [String?] = []
            var failed = false
            var lessonCalls = 0
            let model = LessonCatalogSearchModel(fetchCourses: { cursor in
                requests.append(cursor)
                if cursor == failingCursor, !failed {
                    failed = true
                    throw URLError(.notConnectedToInternet)
                }
                return ContentPage(items: [self.course(cursor ?? "1")], nextAfterId: cursor == nil ? "20" : nil)
            }, fetchLessons: { _, _ in
                lessonCalls += 1
                return ContentPage(items: [], nextAfterId: nil)
            })
            model.start()
            await model.waitForCurrentLoad()
            XCTAssertNotNil(model.errorMessage)
            XCTAssertFalse(model.isComplete)
            XCTAssertEqual(lessonCalls, 0)
            // 等待结束后没有自动重发；显式重试才恢复遍历课程和课文。
            let beforeRetry = requests.count
            model.retry()
            await model.waitForCurrentLoad()
            XCTAssertEqual(requests.count, beforeRetry + (failingCursor == nil ? 2 : 1))
            XCTAssertEqual(model.courses.map(\.id), ["1", "20"])
            XCTAssertEqual(lessonCalls, 2)
            XCTAssertTrue(model.isComplete)
        }
    }

    func testCancelClearsStateAndLateCourseResponseCannotReplaceNewSearch() async {
        let started = expectation(description: "旧课程请求已挂起")
        let waiting = expectation(description: "正在等待旧搜索退出")
        var continuation: CheckedContinuation<ContentPage<LessonCourse>, Never>?
        var calls = 0
        let model = LessonCatalogSearchModel(fetchCourses: { _ in
            calls += 1
            if calls == 1 {
                return await withCheckedContinuation { continuation = $0; started.fulfill() }
            }
            return ContentPage(items: [self.course("new")], nextAfterId: nil)
        }, fetchLessons: { id, _ in
            ContentPage(items: [self.lesson("new-lesson", courseId: id)], nextAfterId: nil)
        })
        model.start()
        await fulfillment(of: [started], timeout: 2)
        let oldLoad = Task { waiting.fulfill(); await model.waitForCurrentLoad() }
        await fulfillment(of: [waiting], timeout: 2)
        model.cancel()
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.courses.isEmpty)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertNil(model.errorMessage)
        model.start()
        await model.waitForCurrentLoad()
        // 模拟服务器忽略取消并返回旧结果；新搜索的行、完成状态和 loading 都不能被回写。
        continuation?.resume(returning: ContentPage(items: [course("old")], nextAfterId: "20"))
        await oldLoad.value
        XCTAssertEqual(model.courses.map(\.id), ["new"])
        XCTAssertEqual(model.results.map { $0.lesson.id }, ["new-lesson"])
        XCTAssertTrue(model.isComplete)
        XCTAssertFalse(model.isLoading)
    }

    func testLateLessonSuccessOrFailureAfterCancellationCannotAffectNewSearch() async {
        for fails in [false, true] {
            let started = expectation(description: "旧课文请求已挂起")
            let waiting = expectation(description: "等待旧课文搜索退出")
            var continuation: CheckedContinuation<ContentPage<LessonSummary>, Error>?
            var lessonCalls = 0
            let model = LessonCatalogSearchModel(fetchCourses: { _ in
                ContentPage(items: [self.course("1")], nextAfterId: nil)
            }, fetchLessons: { id, _ in
                lessonCalls += 1
                if lessonCalls == 1 {
                    return try await withCheckedThrowingContinuation { continuation = $0; started.fulfill() }
                }
                return ContentPage(items: [self.lesson("new", courseId: id)], nextAfterId: nil)
            })
            model.start()
            await fulfillment(of: [started], timeout: 2)
            let oldLoad = Task { waiting.fulfill(); await model.waitForCurrentLoad() }
            await fulfillment(of: [waiting], timeout: 2)
            model.cancel()
            model.start()
            await model.waitForCurrentLoad()
            if fails { continuation?.resume(throwing: URLError(.timedOut)) }
            else { continuation?.resume(returning: ContentPage(items: [lesson("old")], nextAfterId: nil)) }
            await oldLoad.value
            XCTAssertEqual(model.results.map { $0.lesson.id }, ["new"])
            XCTAssertNil(model.errorMessage)
            XCTAssertTrue(model.isComplete)
        }
    }

    func testServiceCancellationStopsAndCanResumeAtSameCursor() async {
        var cursors: [String?] = []
        let model = LessonCatalogSearchModel(fetchCourses: { _ in
            ContentPage(items: [self.course("1")], nextAfterId: nil)
        }, fetchLessons: { _, cursor in
            cursors.append(cursor)
            if cursors.count == 2 { throw CancellationError() }
            return ContentPage(items: [self.lesson(cursor ?? "a")], nextAfterId: cursor == nil ? "20" : nil)
        })
        model.start()
        await model.waitForCurrentLoad()
        XCTAssertEqual(cursors, [nil, "20"])
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.isComplete)
        XCTAssertNotNil(model.errorMessage, "服务主动取消也需要一个可恢复入口，不能一直显示加载中")
        model.retry()
        await model.waitForCurrentLoad()
        XCTAssertEqual(cursors, [nil, "20", "20"])
        XCTAssertTrue(model.isComplete)
    }

    func testRefreshReplacesServerCompletionAndRepeatedCursorsTerminate() async {
        var completed = false
        var courseCalls = 0
        var lessonCalls = 0
        let model = LessonCatalogSearchModel(fetchCourses: { _ in
            courseCalls += 1
            return ContentPage(items: [self.course("1", completed: completed)], nextAfterId: "20")
        }, fetchLessons: { _, _ in
            lessonCalls += 1
            return ContentPage(items: [self.lesson("a", completed: completed)], nextAfterId: "30")
        })
        model.start()
        await model.waitForCurrentLoad()
        XCTAssertEqual(courseCalls, 2)
        XCTAssertEqual(lessonCalls, 2)
        XCTAssertFalse(model.courses[0].isCompleted)
        XCTAssertFalse(model.results[0].lesson.completed)
        completed = true
        model.start()
        await model.waitForCurrentLoad()
        // 完成之后返回或下拉会创建新遍历，不能继续使用上一轮搜索缓存。
        XCTAssertTrue(model.courses[0].isCompleted)
        XCTAssertTrue(model.results[0].lesson.completed)
        XCTAssertEqual(model.results.count, 1)
        XCTAssertEqual(courseCalls, 4)
        XCTAssertEqual(lessonCalls, 4)
    }

    private func course(_ id: String, title: String = "课程", completed: Bool = false) -> LessonCourse {
        LessonCourse(id: id, title: title, description: "", lessonCount: 1, completedCount: completed ? 1 : 0)
    }

    private func lesson(_ id: String, courseId: String = "1", title: String = "课文",
                        completed: Bool = false) -> LessonSummary {
        LessonSummary(id: id, courseId: courseId, title: title, currentVersion: 1, updatedAt: "now", completed: completed)
    }
}

final class LessonCatalogPresentationTests: XCTestCase {
    func testBilingualTitleOnlyUsesTextAlreadyPresentInTitle() {
        // 这些标题都明确带有英文和中文两部分；拆分只改变布局，不生成新的翻译内容。
        for separator in ["\n", " / ", " | ", " — "] {
            let title = LessonCatalogTitle("Coffee\(separator)咖啡")
            XCTAssertEqual(title.title, "Coffee")
            XCTAssertEqual(title.translation, "咖啡")
        }
        for raw in ["Coffee", "咖啡", "Coffee / Tea", "中文 / 标题", "A / B / 中文", ""] {
            let title = LessonCatalogTitle(raw)
            XCTAssertEqual(title.title, raw)
            XCTAssertNil(title.translation, "没有可靠的双语结构时保留原题，不猜测译名")
        }
    }
}

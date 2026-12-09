import Foundation
import XCTest
@testable import EnglishLearning

/// 筛选是纯函数：直接传入目录和历史快照，无需登录、网络或 UserDefaults，也不会读写真实配置。
final class LessonCatalogFilterTests: XCTestCase {
    func testAllLessonsPreserveDirectoryOrderIncludingUnopenedLessons() {
        let lessons = sampleLessons()
        // 历史顺序故意与目录不同；“全部”不能按最近打开排序，也不能丢掉没有历史的课文。
        let result = LessonCatalogFilter.lessons(lessons, courseTitle: "Daily English", query: "",
                                                filter: .all, history: sampleHistory())
        XCTAssertEqual(result.map(\.id), ["done", "learning", "unknown", "unopened"])
    }

    func testOpenedLessonsIncludeCompletedLearningAndUnknownStatus() {
        let result = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: "",
                                                filter: .opened, history: sampleHistory())
        // unknown 表示确实打开过但没有有效进度；它应与完全没有历史的 unopened 区分。
        XCTAssertEqual(result.map(\.id), ["done", "learning", "unknown"])
    }

    // 即使夹具同时带有历史，完成筛选也只能由目录 DTO 的 completed 决定。
    func testCompletedLessonsRequireServerCompletedFlag() {
        let result = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: "",
                                                filter: .completed, history: sampleHistory())
        // learning、未知进度和从未打开都不能冒充已完成。
        XCTAssertEqual(result.map(\.id), ["done"])
    }

    func testLessonSearchIgnoresCaseAndSurroundingWhitespace() {
        for query in ["coffee", "COFFEE", " \n\tCoFfEe\t\n "] {
            let result = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: query,
                                                    filter: .all, history: sampleHistory())
            XCTAssertEqual(result.map(\.id), ["done", "unknown", "unopened"], "查询应去除首尾空白并忽略大小写")
        }
        // 全空白输入等价于清空搜索；中间的空格则仍属于标题内容，不应被随意删除。
        let blank = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: " \n\t ",
                                               filter: .opened, history: sampleHistory())
        XCTAssertEqual(blank.map(\.id), ["done", "learning", "unknown"])
        let phrase = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: "COFFEE BREAK",
                                                filter: .all, history: [])
        XCTAssertEqual(phrase.map(\.id), ["unopened"])
    }

    func testLessonTitleSearchIntersectsEachRecordFilter() {
        let cases: [(LessonRecordFilter, [String])] = [
            (.all, ["done", "unknown", "unopened"]),
            (.opened, ["done", "unknown"]),
            (.completed, ["done"])
        ]
        for (filter, expected) in cases {
            // learning 有打开记录但标题不命中；unopened 标题命中但没有记录，可同时发现并集错误。
            let result = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: "coffee",
                                                    filter: filter, history: sampleHistory())
            XCTAssertEqual(result.map(\.id), expected, "标题命中和记录条件必须同时满足：\(filter)")
        }
    }

    func testCourseTitleSearchIncludesItsLessonsSubjectToRecordFilter() {
        let cases: [(LessonRecordFilter, [String])] = [
            (.all, ["done", "learning", "unknown", "unopened"]),
            (.opened, ["done", "learning", "unknown"]),
            (.completed, ["done"])
        ]
        for (filter, expected) in cases {
            // 只有课程名含 English；命中父课程应保留合格子课文，但仍必须执行记录筛选。
            let result = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: " \nENGLISH ",
                                                    filter: filter, history: sampleHistory())
            XCTAssertEqual(result.map(\.id), expected)
        }
        let noMatch = LessonCatalogFilter.lessons(sampleLessons(), courseTitle: "Daily English", query: "not-present",
                                                 filter: .opened, history: sampleHistory())
        XCTAssertTrue(noMatch.isEmpty, "有打开历史也不能绕过不匹配的搜索词")
    }

    func testServerFlagOverridesOldAndCurrentLocalCompletionSnapshots() {
        let lessons = [summary("old", title: "旧版已完成", version: 2),
                       summary("current", title: "本版已完成", version: 2, completed: true)]
        let history = [entry("old", version: 1, completed: true),
                       entry("current", version: 2, completed: true)]
        // 服务端拒绝旧完成状态时不信本机快照；服务端的 true 也不要求本机保存相同版本。
        XCTAssertEqual(LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                                   filter: .completed, history: []).map(\.id), ["current"])
        let completed = LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                                   filter: .completed, history: history)
        XCTAssertEqual(completed.map(\.id), ["current"])
        let opened = LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                                filter: .opened, history: history)
        XCTAssertEqual(opened.map(\.id), ["old", "current"])
        let all = LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                             filter: .all, history: history)
        XCTAssertEqual(all.map(\.id), ["old", "current"])
    }

    func testUnknownLessonHistoryDoesNotCreateRowsOrMatchExistingLessons() {
        let lessons = [summary("known", title: "当前课文")]
        let history = [entry("removed", completed: true)]
        // 旧历史可能属于已删除或尚未出现在目录中的课文，筛选只能返回输入目录已有的行。
        for filter in [LessonRecordFilter.opened, .completed] {
            let result = LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                                    filter: filter, history: history)
            XCTAssertTrue(result.isEmpty)
        }
        let all = LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                             filter: .all, history: history)
        XCTAssertEqual(all.map(\.id), ["known"])
    }

    func testSameLessonIDFromDifferentCourseDoesNotMatchHistory() {
        let lessons = [summary("shared", courseId: "course", title: "当前课文")]
        let foreign = entry("shared", courseId: "other-course", completed: true)
        // 只比较课文 ID 会把另一课程的完成记录错误套用到这里，必须同时匹配 courseId。
        for filter in [LessonRecordFilter.opened, .completed] {
            let result = LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                                    filter: filter, history: [foreign])
            XCTAssertTrue(result.isEmpty)
        }
        let matching = entry("shared", completed: true)
        let result = LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                                filter: .opened, history: [foreign, matching])
        // 课程 ID 的隔离用于本机“打开过”；完成筛选完全不依赖这些历史记录。
        XCTAssertEqual(result.map(\.id), ["shared"], "前面出现同 ID 的外课程记录不能遮蔽后面的正确记录")
    }

    func testCourseFiltersCoverAllOpenedAndCompletedWithStableOrder() {
        let courses = sampleCourses()
        let history = courseHistory()
        let cases: [(LessonRecordFilter, [String])] = [
            (.all, ["empty", "learning-course", "done-course", "unknown-course"]),
            (.opened, ["learning-course", "done-course", "unknown-course"]),
            (.completed, ["done-course"])
        ]
        for (filter, expected) in cases {
            // 一门课程必须全部完成；历史中任意一篇完成不再代表整门课程完成。
            let result = LessonCatalogFilter.courses(courses, query: "", filter: filter, history: history)
            XCTAssertEqual(result.map(\.id), expected)
        }
    }

    func testCourseSearchIgnoresCaseAndWhitespaceAndIntersectsHistory() {
        let cases: [(LessonRecordFilter, [String])] = [
            (.all, ["empty", "done-course", "unknown-course"]),
            (.opened, ["done-course", "unknown-course"]),
            (.completed, ["done-course"])
        ]
        for (filter, expected) in cases {
            for query in ["english", "ENGLISH", " \n\tEnGliSh \n"] {
                let result = LessonCatalogFilter.courses(sampleCourses(), query: query,
                                                        filter: filter, history: courseHistory())
                XCTAssertEqual(result.map(\.id), expected)
            }
        }
        // 只输入空格应恢复该记录档位的完整课程集合，而不是把所有课程隐藏。
        let blank = LessonCatalogFilter.courses(sampleCourses(), query: " \n\t ",
                                               filter: .opened, history: courseHistory())
        XCTAssertEqual(blank.map(\.id), ["learning-course", "done-course", "unknown-course"])
        let noMatch = LessonCatalogFilter.courses(sampleCourses(), query: "not-present",
                                                 filter: .completed, history: courseHistory())
        XCTAssertTrue(noMatch.isEmpty)
    }

    func testUnknownCourseHistoryIsIgnoredAndLessonTitleDoesNotSearchCourseList() {
        let courses = [LessonCourse(id: "known", title: "Daily English", description: "Coffee")]
        let foreign = entry("removed", courseId: "removed-course", title: "Coffee", completed: true)
        // 不存在的课程不能凭历史被凭空添加，description 也不是 courses API 的搜索字段。
        XCTAssertEqual(LessonCatalogFilter.courses(courses, query: "", filter: .all, history: [foreign]).map(\.id), ["known"])
        for filter in [LessonRecordFilter.opened, .completed] {
            XCTAssertTrue(LessonCatalogFilter.courses(courses, query: "", filter: filter, history: [foreign]).isEmpty)
        }
        let ownLesson = entry("known-lesson", courseId: "known", title: "Coffee", completed: true)
        let result = LessonCatalogFilter.courses(courses, query: "Coffee", filter: .all, history: [ownLesson])
        // 这里只筛选课程卡；全局课文命中由 LessonCatalogSearchModel 汇总，不能用历史标题伪造命中。
        XCTAssertTrue(result.isEmpty, "课程卡只匹配课程名，课文结果单独搜索目录")
    }

    func testCourseCompletionUsesStrictNonemptyEqualityRegardlessOfHistory() {
        // 包括超额和负数，能发现错误使用 >= 或仅比较两个 0 的实现。
        let counts = [(0, 0), (3, 1), (3, 3), (3, 4), (-1, -1), (1, 0)]
        let courses = counts.enumerated().map { index, pair in
            LessonCourse(id: String(index), title: "课程", description: "",
                         lessonCount: pair.0, completedCount: pair.1)
        }
        let history = courses.map { entry("opened-\($0.id)", courseId: $0.id, completed: true) }
        for records in [history, []] {
            XCTAssertEqual(LessonCatalogFilter.courses(courses, query: "", filter: .completed,
                                                       history: records).map(\.id), ["2"])
        }
    }

    func testServerCompletionDoesNotRequireMatchingHistoryVersionOrLocalCompletion() {
        let lessons = [summary("remote", title: "远端完成", version: 2, completed: true),
                       summary("local", title: "本机完成", version: 2)]
        let history = [entry("remote", version: 1, completed: false),
                       entry("local", version: 2, completed: true)]
        // 同版本的本机 true 也不能盖过服务端 false；旧版本历史不会拦截服务端 true。
        XCTAssertEqual(LessonCatalogFilter.lessons(lessons, courseTitle: "课程", query: "",
                                                   filter: .completed, history: history).map(\.id), ["remote"])
    }

    /// 目录顺序与历史顺序不同，同时安排标题命中但没有历史、以及有历史但标题不命中的样本。
    private func sampleLessons() -> [LessonSummary] {
        // 完成状态显式放在目录对象上，防止测试意外继续依赖本机历史。
        [summary("done", title: "Morning Coffee", completed: true), summary("learning", title: "Train Ride"),
         summary("unknown", title: "Coffee Shop"), summary("unopened", title: "Coffee Break")]
    }

    private func sampleHistory() -> [LessonHistoryEntry] {
        [entry("unknown"), entry("done", completed: true), entry("learning", completed: false)]
    }

    /// 课程列表使用不同记录状态，empty 位于首行可证明筛选保留目录顺序。
    private func sampleCourses() -> [LessonCourse] {
        [LessonCourse(id: "empty", title: "English Basics", description: ""),
         LessonCourse(id: "learning-course", title: "Travel Stories", description: ""),
         // 已完成课程必须非空且计数相等，其他样本缺省为 0/0 的未完成课程。
         LessonCourse(id: "done-course", title: "Daily English", description: "", lessonCount: 2, completedCount: 2),
         LessonCourse(id: "unknown-course", title: "English Stories", description: "")]
    }

    private func courseHistory() -> [LessonHistoryEntry] {
        [entry("unknown", courseId: "unknown-course"),
         entry("learning-first", courseId: "done-course", completed: false),
         entry("done", courseId: "done-course", completed: true),
         entry("learning", courseId: "learning-course", completed: false)]
    }

    /// 目录的 completed 与本机历史分别构造，便于覆盖两者相反时的服务端优先规则。
    private func summary(_ id: String, courseId: String = "course", title: String,
                         version: Int = 1, completed: Bool = false) -> LessonSummary {
        LessonSummary(id: id, courseId: courseId, title: title, currentVersion: version,
                      updatedAt: "2026-12-08T00:00:00Z", completed: completed)
    }

    /// nil 表示无进度；true 和 false 分别构造已完成及学习中，让夹具经过正式状态转换 API。
    private func entry(_ id: String, courseId: String = "course", title: String = "历史标题",
                       version: Int = 1, completed: Bool? = nil) -> LessonHistoryEntry {
        let progress = completed.map {
            LessonProgress(contentVersion: version, sentenceIndex: 0, positionMs: 0, completed: $0)
        }
        return LessonHistoryEntry(lesson: LessonDetail(id: id, courseId: courseId, title: title,
                                                       version: version, sentences: [], progress: progress))
    }
}

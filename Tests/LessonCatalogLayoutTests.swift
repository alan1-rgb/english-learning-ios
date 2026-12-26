import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 覆盖 P8「我的课程 + 课程目录」原型对齐新增的纯展示逻辑：
/// 1. `LessonCourseArtworkStyle`：按 courseId 稳定映射三套 Speaker 主题封面，跨重启与跨页面一致；
/// 2. `LessonResumeSummary`：无历史不伪造继续学习卡、有历史不编造虚假进度百分比、旧详情不串台；
/// 3. `LessonCatalogLessonStatus`：服务端完成态优先、旧本机已完成记录不冒充当前已完成、跨课程 ID 隔离；
/// 4. `LessonCatalogCourseSubtitle`：课程完成统计与可选简介去空白逻辑。
final class LessonCatalogLayoutTests: XCTestCase {
    @MainActor
    func testCourseAndLessonRowsUseCompactListSpacingWithoutShrinkingTheirOwnContent() async throws {
        let course = LessonCourse(
            id: "course-layout", title: "海岸故事", description: "海边生活", lessonCount: 8, completedCount: 3
        )
        let lesson = LessonSummary(
            id: "lesson-layout", courseId: course.id, title: "A Day by the Sea", currentVersion: 1,
            updatedAt: "2026-12-26T00:00:00Z", completed: false
        )
        let content = VStack(alignment: .leading, spacing: Tokens.CompactList.groupSpacing) {
            CatalogSectionHeader(title: "全部课程", filter: .constant(.all), showsFilterMenu: false)
            LessonCatalogCourseRow(course: course)
            LessonCatalogLessonRow(lesson: lesson, number: 1)
        }
        .frame(width: 369)
        .padding(.horizontal, Tokens.CompactList.pageGutter)
        .uiLayoutProbe("catalog.list")
        let context = SessionContext()
        let tokenStore = InMemoryTokenStore(token: "catalog-layout-test")
        let client = APIClient(tokenStore: tokenStore, notificationCenter: NotificationCenter(), sessionContext: context)
        let session = AuthSession(tokenStore: tokenStore, service: AuthService(client: client), sessionContext: context)
        let controller = UIHostingController(rootView: AnyView(content.environmentObject(session)))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        try await waitForCatalogLayout(window) {
            self.catalogMeasure("catalog.section.title", in: window) != nil &&
                self.catalogMeasure("catalog.course.row", in: window) != nil &&
                self.catalogMeasure("catalog.lesson.row", in: window) != nil
        }
        let list = try catalogFrame("catalog.list", in: window)
        let sectionTitle = try catalogFrame("catalog.section.title", in: window)
        let courseRow = try catalogFrame("catalog.course.row", in: window)
        let lessonRow = try catalogFrame("catalog.lesson.row", in: window)
        let artwork = try catalogFrame("catalog.course.artwork", in: window)
        let icon = try catalogFrame("catalog.lesson.icon", in: window)

        XCTAssertEqual(list.minX, 0, accuracy: 1)
        XCTAssertEqual(sectionTitle.minX, Tokens.CompactList.pageGutter, accuracy: 1,
                       "分组标题和课程/课文列表必须共享同一条左对齐线")
        XCTAssertEqual(courseRow.minX, Tokens.CompactList.pageGutter, accuracy: 1)
        XCTAssertEqual(courseRow.maxX, 393 - Tokens.CompactList.pageGutter, accuracy: 1)
        XCTAssertEqual(lessonRow.minX, sectionTitle.minX, accuracy: 1)
        XCTAssertEqual(courseRow.minX, sectionTitle.minX, accuracy: 1)
        XCTAssertEqual(lessonRow.minY - courseRow.maxY, Tokens.CompactList.groupSpacing, accuracy: 1)
        XCTAssertEqual(artwork.size, CGSize(width: 77, height: 75), "课程封面沿用原本的实际结构尺寸")
        XCTAssertEqual(icon.size, CGSize(width: 40, height: 40), "课文状态图标不套用设置页的 29pt 图标令牌")
        XCTAssertEqual(Tokens.CompactList.rowPadding, 12)
        XCTAssertEqual(Tokens.CompactList.cardRadius, 14)
    }

    func testCourseArtworkStyleIsDeterministicAndCoversAllVariants() {
        // 同一个 courseId 重复计算必须得到完全一致的主题样式和场景编号，保证课程卡与目录横幅画面统一。
        let first = LessonCourseArtworkStyle.style(for: "course-coast-101")
        let second = LessonCourseArtworkStyle.style(for: "course-coast-101")
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.sceneType, second.rawValue)

        // 空字符串也不能崩溃，必须安全落入有效主题集合。
        XCTAssertTrue(LessonCourseArtworkStyle.allCases.contains(LessonCourseArtworkStyle.style(for: "")))

        // 给定一批不同课程 ID，三套海岸插画主题都应能被命中，不会全部挤到同一个槽位。
        let styles = Set((0..<30).map { LessonCourseArtworkStyle.style(for: "course-\($0)") })
        XCTAssertEqual(styles, Set(LessonCourseArtworkStyle.allCases))
    }

    func testResumeSummaryReturnsNilWhenHistoryIsEmpty() {
        let courses = [LessonCourse(id: "c1", title: "海岸故事", description: "自然与海岸", lessonCount: 3, completedCount: 1)]
        XCTAssertNil(LessonResumeSummary(history: [], courses: courses), "没有本机历史时不能凭空伪造继续学习卡")
    }

    func testResumeSummaryRespectsSnapshotStatusWithoutFabricatingPercent() {
        let course = LessonCourse(id: "c1", title: "海岸故事", description: "自然与海岸", lessonCount: 3, completedCount: 1)

        // 场景 1：本机历史明确标记为已完成，尚未拉取服务端详情时允许直接展示 100%。
        let completedEntry = historyEntry(id: "l1", courseId: "c1", title: "A Day by the Sea", status: .completed)
        let completedSummary = LessonResumeSummary(history: [completedEntry], courses: [course])
        XCTAssertEqual(completedSummary?.lessonId, "l1")
        XCTAssertEqual(completedSummary?.courseId, "c1")
        XCTAssertEqual(completedSummary?.lessonTitle, "A Day by the Sea")
        XCTAssertEqual(completedSummary?.contextLabel, "海岸故事")
        XCTAssertEqual(completedSummary?.navigationCourseTitle, "海岸故事")
        XCTAssertEqual(completedSummary?.percent, 100)
        XCTAssertEqual(completedSummary?.artworkStyle, LessonCourseArtworkStyle.style(for: "c1"))

        // 场景 2：本机历史为学习中且尚未加载服务端详情，绝不能伪造百分比，应显示「学习中」。
        let learningEntry = historyEntry(id: "l2", courseId: "c1", title: "The Lighthouse", status: .learning)
        let learningSummary = LessonResumeSummary(history: [learningEntry], courses: [course])
        XCTAssertNil(learningSummary?.percent, "缺少服务端进度详情时不能编造阅读百分比")
        XCTAssertEqual(learningSummary?.statusText, "学习中")

        // 场景 3：无进度快照且目标课程暂未在已加载列表中出现，文案回退「继续学习」，导航参数回退「课程」供阅读页补查。
        let openedEntry = historyEntry(id: "l3", courseId: "c-unloaded", title: "A Quiet Morning", status: nil)
        let openedSummary = LessonResumeSummary(history: [openedEntry], courses: [course])
        XCTAssertEqual(openedSummary?.contextLabel, "继续学习")
        XCTAssertEqual(openedSummary?.navigationCourseTitle, "课程")
        XCTAssertNil(openedSummary?.percent)
        XCTAssertEqual(openedSummary?.statusText, "最近打开")
    }

    func testResumeSummaryUsesLoadedDetailOnlyWhenLessonIDMatches() {
        let recent = historyEntry(id: "l2", courseId: "c1", title: "旧标题快照", status: .learning)
        let matchingDetail = LessonDetail(
            id: "l2",
            courseId: "c2",
            title: "The Lighthouse",
            version: 2,
            sentences: [
                LessonSentence(text: "Line 1.", translation: "第一句", startMs: nil, endMs: nil),
                LessonSentence(text: "Line 2.", translation: "第二句", startMs: nil, endMs: nil)
            ],
            progress: LessonProgress(contentVersion: 2, sentenceIndex: 1, positionMs: 0, completed: false)
        )

        // 服务端详情 ID 与最近历史一致时，采信最新标题、课程名、课次和真实百分比。
        let matched = LessonResumeSummary(
            history: [recent],
            courses: [],
            loadedDetail: matchingDetail,
            loadedCourseTitle: "山间日记",
            loadedLessonNumber: 2,
            loadedPercent: 50
        )
        XCTAssertEqual(matched?.courseId, "c2")
        XCTAssertEqual(matched?.lessonTitle, "The Lighthouse")
        XCTAssertEqual(matched?.contextLabel, "山间日记 · 第 2 课")
        XCTAssertEqual(matched?.navigationCourseTitle, "山间日记")
        XCTAssertEqual(matched?.percent, 50)
        XCTAssertNil(matched?.statusText)
        XCTAssertEqual(matched?.artworkStyle, LessonCourseArtworkStyle.style(for: "c2"))

        // 服务端详情属于另一篇旧课文时，必须忽略旧详情，防止把旧课进度或课次错贴到新课文卡片上。
        let staleDetail = LessonDetail(
            id: "l-old",
            courseId: "c-old",
            title: "Stale Lesson",
            version: 1,
            sentences: [],
            progress: nil
        )
        let isolated = LessonResumeSummary(
            history: [recent],
            courses: [LessonCourse(id: "c1", title: "海岸故事", description: "", lessonCount: 3, completedCount: 0)],
            loadedDetail: staleDetail,
            loadedCourseTitle: "旧课程",
            loadedLessonNumber: 9,
            loadedPercent: 88
        )
        XCTAssertEqual(isolated?.courseId, "c1")
        XCTAssertEqual(isolated?.lessonTitle, "旧标题快照")
        XCTAssertEqual(isolated?.contextLabel, "海岸故事")
        XCTAssertNil(isolated?.percent, "旧课文的加载结果不能污染新课文的百分比")
        XCTAssertEqual(isolated?.statusText, "学习中")
    }

    func testLessonStatusPrefersServerCompletionAndIsolatesAcrossCourses() {
        let serverCompleted = LessonSummary(
            id: "l1", courseId: "c1", title: "Lesson 1", currentVersion: 2, updatedAt: "2026-12-01T00:00:00Z", completed: true
        )
        let staleLearningHistory = [historyEntry(id: "l1", courseId: "c1", title: "Lesson 1", status: .learning)]

        // 服务端 completed=true 优先级最高，即便本机历史还是旧的 learning 也应显示已完成与勾选图标。
        let completedStatus = LessonCatalogLessonStatus(lesson: serverCompleted, history: staleLearningHistory)
        XCTAssertEqual(completedStatus, .completed)
        XCTAssertTrue(completedStatus.isCompleted)
        XCTAssertEqual(completedStatus.symbol, "checkmark")
        XCTAssertEqual(completedStatus.subtitle(number: 1), "第 1 课 · 已完成")
        XCTAssertEqual(completedStatus.subtitle(number: 1, courseTitle: "海岸故事"), "海岸故事 · 第 1 课 · 已完成")

        // 服务端未完成但本机历史记过旧版本的 completed 时，不得冒充已完成，应保守显示「本机打开过」。
        let serverIncomplete = LessonSummary(
            id: "l2", courseId: "c1", title: "Lesson 2", currentVersion: 3, updatedAt: "2026-12-01T00:00:00Z", completed: false
        )
        let staleCompletedHistory = [historyEntry(id: "l2", courseId: "c1", title: "Lesson 2", status: .completed)]
        let downgradedStatus = LessonCatalogLessonStatus(lesson: serverIncomplete, history: staleCompletedHistory)
        XCTAssertEqual(downgradedStatus, .opened)
        XCTAssertFalse(downgradedStatus.isCompleted)
        XCTAssertEqual(downgradedStatus.symbol, "book.closed")
        XCTAssertEqual(downgradedStatus.subtitle(number: 2), "第 2 课 · 本机打开过")

        // 服务端未完成且本机历史为 learning，显示「学习中」。
        let learningStatus = LessonCatalogLessonStatus(
            lesson: serverIncomplete,
            history: [historyEntry(id: "l2", courseId: "c1", title: "Lesson 2", status: .learning)]
        )
        XCTAssertEqual(learningStatus, .learning)
        XCTAssertEqual(learningStatus.subtitle(number: 2), "第 2 课 · 学习中")

        // 跨课程 ID 隔离：相同 lesson.id 但 courseId 不同的历史不得命中当前课程的课文。
        let otherCourseHistory = [historyEntry(id: "l2", courseId: "c-other", title: "Lesson 2", status: .learning)]
        let unreadStatus = LessonCatalogLessonStatus(lesson: serverIncomplete, history: otherCourseHistory)
        XCTAssertEqual(unreadStatus, .unread)
        XCTAssertEqual(unreadStatus.subtitle(number: 3), "第 3 课 · 未读")
    }

    func testCourseSubtitleFormatsStatsAndTrimsBlankDescription() {
        let withDescription = LessonCourse(
            id: "c1", title: "海岸故事", description: "  自然与海岸  \n", lessonCount: 5, completedCount: 2
        )
        XCTAssertEqual(LessonCatalogCourseSubtitle.statsText(for: withDescription), "共 5 课 · 已完成 2 课")
        XCTAssertEqual(LessonCatalogCourseSubtitle.trimmedDescription(for: withDescription), "自然与海岸")

        let blankDescription = LessonCourse(
            id: "c2", title: "旅行英语", description: "   \t  ", lessonCount: 3, completedCount: 0
        )
        XCTAssertEqual(LessonCatalogCourseSubtitle.statsText(for: blankDescription), "共 3 课 · 已完成 0 课")
        XCTAssertNil(LessonCatalogCourseSubtitle.trimmedDescription(for: blankDescription))
    }

    @MainActor
    private func waitForCatalogLayout(
        _ window: UIWindow,
        matches: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            window.layoutIfNeeded()
            if matches() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("课程列表测量点未在 5 秒内就位")
    }

    @MainActor
    private func catalogMeasure(_ identifier: String, in window: UIWindow) -> UIView? {
        descendants(window).first { $0.accessibilityIdentifier == "ui.measure.\(identifier)" }
    }

    @MainActor
    private func catalogFrame(_ identifier: String, in window: UIWindow) throws -> CGRect {
        let view = try XCTUnwrap(catalogMeasure(identifier, in: window), "未找到课程列表测量点：\(identifier)")
        return view.convert(view.bounds, to: window)
    }

    @MainActor
    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func historyEntry(
        id: String,
        courseId: String,
        title: String,
        status: LessonHistoryEntry.Status?
    ) -> LessonHistoryEntry {
        let progress: LessonProgress?
        switch status {
        case .completed:
            progress = LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: 0, completed: true)
        case .learning:
            progress = LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: 0, completed: false)
        case nil:
            progress = nil
        }
        let detail = LessonDetail(
            id: id,
            courseId: courseId,
            title: title,
            version: 1,
            sentences: [],
            progress: progress
        )
        return LessonHistoryEntry(lesson: detail)
    }
}

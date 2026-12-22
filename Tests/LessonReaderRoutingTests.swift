import SwiftUI
import XCTest
@testable import EnglishLearning

/// 验证 `LessonReaderDestination` 值类型导航路由在 3 个外层 `NavigationStack(path:)` 宿主
/// （`LessonsView`、`HomeView`、`MeView`）上的压栈、底栏高亮映射、出栈恢复、重置清理与脱敏面包屑行为。
@MainActor
final class LessonReaderRoutingTests: XCTestCase {
    func testHomeNavigationPushesAndPopsLessonReaderDestinationsWithConsistentTabHighlight() {
        var breadcrumbs: [String] = []
        let home = HomeNavigationState(recordBreadcrumb: { breadcrumbs.append($0) })

        // 1. 首页先推入一篇课文阅读页（高亮切至 .lessons）。
        let readerPage = HomePage.reader(id: "10", course: "3", title: "新概念英语3", blind: false)
        XCTAssertTrue(home.push(readerPage))
        XCTAssertEqual(home.path.count, 1)
        XCTAssertEqual(home.highlightedTab, .lessons)

        // 2. 在课文阅读页内通过值类型路由推入「逐句听写」：栈深变为 2，底栏保持高亮 .lessons。
        let dictationRoute = LessonReaderDestination.dictation(lessonId: "10", version: 2, initialSentenceIndex: 3)
        XCTAssertTrue(home.pushLessonReaderDestination(dictationRoute))
        XCTAssertEqual(home.path.count, 2)
        XCTAssertEqual(home.highlightedTab, .lessons)
        XCTAssertEqual(breadcrumbs.last, "push:lesson:dictation")

        // 3. 从听写返回课文（path.count 2 -> 1）：同步路径计数后底栏仍归属课文（.lessons）。
        home.path.removeLast()
        home.syncPathCount(home.path.count)
        XCTAssertEqual(home.path.count, 1)
        XCTAssertEqual(home.highlightedTab, .lessons)

        // 4. 在课文内打开「偏好设置」再返回，验证底栏切到 .me 后返回课文能恢复 .lessons。
        XCTAssertTrue(home.pushLessonReaderDestination(.settings))
        XCTAssertEqual(home.path.count, 2)
        XCTAssertEqual(home.highlightedTab, .me)
        XCTAssertEqual(breadcrumbs.last, "push:lesson:settings")

        home.path.removeLast()
        home.syncPathCount(home.path.count)
        XCTAssertEqual(home.highlightedTab, .lessons)

        // 5. 在课文内打开查词完整释义（带 Hashable 的 DictionaryLessonSource），高亮归属 .study。
        let source = DictionaryLessonSource(lessonId: "10", contentVersion: 2, sentenceIndex: 3)
        let wordRoute = LessonReaderDestination.wordDetail(wordID: "9007199254740993", source: source)
        XCTAssertTrue(home.pushLessonReaderDestination(wordRoute))
        XCTAssertEqual(home.path.count, 2)
        XCTAssertEqual(home.highlightedTab, .study)
        XCTAssertEqual(breadcrumbs.last, "push:lesson:wordDetail")

        // 6. 记下当前逻辑代次，随后点底部「首页」触发 resetToRoot()：
        //    路径彻底清空、高亮回 .home，且旧代次听写页的延迟 onAppear 不得污染 .home 高亮。
        let staleGeneration = home.navigationGeneration
        home.resetToRoot()
        XCTAssertTrue(home.path.isEmpty)
        XCTAssertEqual(home.highlightedTab, .home)
        XCTAssertNotEqual(home.navigationGeneration, staleGeneration)

        home.handleLessonReaderDestinationAppear(dictationRoute, for: staleGeneration)
        XCTAssertEqual(home.highlightedTab, .home, "过期代次的延迟 onAppear 不能把首页高亮改回 .lessons")
    }

    func testLessonsAndMePathsAcceptLessonReaderDestinationsAndResetCleanly() {
        let root = RootTabNavigationState(initialTab: .lessons)
        let dictationRoute = LessonReaderDestination.dictation(lessonId: "10", version: 1, initialSentenceIndex: 0)

        // 模拟「课文」Tab 路径：我的课程 -> 课文 -> 听写。
        root.lessonsPath.append(LessonsRoute.lesson(lessonId: "10", courseId: "3", courseTitle: "新概念3"))
        root.lessonsPath.append(dictationRoute)
        XCTAssertEqual(root.lessonsPath.count, 2)

        // 点击底栏「课文」回到根页应一键清空两层路径。
        root.selectTab(.lessons)
        XCTAssertTrue(root.lessonsPath.isEmpty)

        // 模拟「我的」Tab 路径：我的 -> 学习历史 -> 课文 -> 听写。
        root.selectTab(.me)
        root.mePath.append(AppRoute.learningHistory)
        root.mePath.append(LessonsRoute.lesson(lessonId: "10", courseId: "3", courseTitle: "课程"))
        root.mePath.append(dictationRoute)
        XCTAssertEqual(root.mePath.count, 3)

        // 再次点击「我的」应一次性清空全部三级路径。
        root.selectTab(.me)
        XCTAssertTrue(root.mePath.isEmpty)
    }

    func testLessonReaderDestinationHashableAndSanitizedBreadcrumbsContainNoSensitiveIDs() {
        let sourceA = DictionaryLessonSource(lessonId: "101", contentVersion: 2, sentenceIndex: 4)
        let sourceB = DictionaryLessonSource(lessonId: "101", contentVersion: 2, sentenceIndex: 4)
        let routes: Set<LessonReaderDestination> = [
            .dictation(lessonId: "101", version: 2, initialSentenceIndex: 4),
            .dictation(lessonId: "101", version: 2, initialSentenceIndex: 4),
            .settings,
            .wordDetail(wordID: "8888", source: sourceA),
            .wordDetail(wordID: "8888", source: sourceB)
        ]
        XCTAssertEqual(routes.count, 3, "等价的值类型路由在集合中应自然去重")

        // 验证所有路由面包屑均为静态脱敏标识，绝不夹带 lessonId 或 wordID。
        for route in routes {
            XCTAssertFalse(route.breadcrumbName.contains("101"))
            XCTAssertFalse(route.breadcrumbName.contains("8888"))
        }
    }
}

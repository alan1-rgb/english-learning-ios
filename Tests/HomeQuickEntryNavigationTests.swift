import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 首页快捷练习与全站 5 Tab 确定性导航状态机回归测试：
/// 零网络等待、零异步睡眠，直接复用生产路由解析器 `HomeRouteResolver` 与根状态机 `RootTabNavigationState`，
/// 完整覆盖修复计划 D.1 节的全部核心不变量：
/// 1. 无本机阅读历史下，4 个快捷练习入口的全部 `4 × 4 = 16` 组有序两两组合（重点覆盖真机崩溃路径「听力 -> 首页 -> 阅读」）；
/// 2. 有本机阅读历史下，4 个快捷练习入口的全部 `4 × 4 = 16` 组有序两两组合，含双击去重、过期 `onAppear` 代次过滤与系统手势返回；
/// 3. 非首页 4 个 Tab（`.lessons` / `.me` / `.study` / `.chat`）的深层导航重置与干净根页幂等性；
/// 4. 脱敏面包屑检查：绝不泄漏课文 ID、课程 ID 或中文标题；
/// 5. 最小化 `RootTabView` 装配冒烟测试。
@MainActor
final class HomeQuickEntryNavigationTests: XCTestCase {
    /// 引用类型面包屑记录器：避免在测试中既通过闭包捕获修改值类型数组又通过 `inout` 传入辅助方法而触发 Swift 独占访问冲突。
    private final class BreadcrumbRecorder {
        var items: [String] = []
        var last: String? { items.last }
        var count: Int { items.count }

        func append(_ item: String) {
            items.append(item)
        }
    }

    /// D.1-1：无本机阅读历史 × 4 快捷入口全矩阵（`4 × 4 = 16` 组有序两两组合）。
    /// 每组依次执行：`打开 entryA -> 点底部首页 Tab -> 打开 entryB -> 点底部首页 Tab`。
    /// 特别验证无历史时「阅读/听力」走 `showAllCourses()` 切去 `.lessons` 并幂等清栈，
    /// 而「口语/语法」在 `.home` 单一永久栈内推入并在点首页时安全清栈。
    func testNoHistoryQuickEntriesAllSixteenOrderedPairs() {
        let breadcrumbs = BreadcrumbRecorder()
        let root = RootTabNavigationState(initialTab: .home) { breadcrumbs.append($0) }
        let entries = HubRoute.quickEntries
        XCTAssertEqual(entries, [.reading, .listening, .speaking, .grammar])

        var pairCount = 0
        for firstEntry in entries {
            for secondEntry in entries {
                pairCount += 1
                let label = "无历史组合 #\(pairCount)(\(firstEntry.rawValue) -> home -> \(secondEntry.rawValue) -> home)"

                // 第一步：从首页点击 entryA。
                verifyNoHistoryEntry(firstEntry, on: root, breadcrumbs: breadcrumbs, label: "\(label) [首步]")

                // 第二步：点击底部「首页」Tab 返回首页根页。
                let generationBeforeHome1 = root.homeNavigation.navigationGeneration
                let hadHomeStack1 = !root.homeNavigation.path.isEmpty
                root.selectTab(.home)
                XCTAssertEqual(root.selection, .home, "\(label)：首次点首页 Tab 必须切回 .home")
                XCTAssertTrue(root.homeNavigation.path.isEmpty, "\(label)：首次回首页后首页路径必须为空")
                XCTAssertTrue(root.homeNavigation.pushedPages.isEmpty, "\(label)：首次回首页后镜像栈必须为空")
                XCTAssertEqual(root.effectiveHighlightedTab, .home, "\(label)：首次回首页后底栏高亮必须为 .home")
                XCTAssertEqual(
                    root.homeNavigation.navigationGeneration,
                    hadHomeStack1 ? generationBeforeHome1 &+ 1 : generationBeforeHome1,
                    "\(label)：非空首页栈回首页应递增逻辑代次，空栈回首页必须幂等"
                )
                // 旧代次残留子页若延迟触发 onAppear，不得覆写 .home 高亮。
                root.homeNavigation.handleDestinationAppear(.speaking, for: generationBeforeHome1)
                root.homeNavigation.handleDestinationAppear(.grammar, for: generationBeforeHome1)
                XCTAssertEqual(root.effectiveHighlightedTab, .home)

                // 第三步：点击 entryB（当 firstEntry == .listening && secondEntry == .reading 时即本次真机必现闪退路径）。
                verifyNoHistoryEntry(secondEntry, on: root, breadcrumbs: breadcrumbs, label: "\(label) [次步]")

                // 第四步：再次点击底部「首页」Tab 完成闭环。
                root.selectTab(.home)
                XCTAssertEqual(root.selection, .home, "\(label)：二次点首页 Tab 必须切回 .home")
                XCTAssertTrue(root.homeNavigation.path.isEmpty)
                XCTAssertTrue(root.homeNavigation.pushedPages.isEmpty)
                XCTAssertEqual(root.effectiveHighlightedTab, .home)
            }
        }

        XCTAssertEqual(pairCount, 16, "必须完整覆盖 4×4 = 16 组有序两两组合")
    }

    /// D.1-2：有本机阅读历史 × 4 快捷入口全矩阵（`4 × 4 = 16` 组有序两两组合）。
    /// 验证阅读（`blind: false`）、听力（`blind: true`）、口语、语法全部在 `.home` 单一永久栈内推入，
    /// 同时逐组校验听写草稿重置触发条件、双击去重、过期 `onAppear` 代次过滤与系统手势返回同步。
    func testWithHistoryQuickEntriesAllSixteenOrderedPairs() {
        let breadcrumbs = BreadcrumbRecorder()
        let root = RootTabNavigationState(initialTab: .home) { breadcrumbs.append($0) }
        let sampleLesson = LessonDetail(
            id: "20",
            courseId: "7",
            title: "测试课文",
            version: 1,
            sentences: [],
            progress: nil
        )
        let recent = LessonHistoryEntry(lesson: sampleLesson)
        let courses = [LessonCourse(id: "7", title: "测试课程", description: "简介", lessonCount: 3, completedCount: 1)]
        let entries = HubRoute.quickEntries

        var pairCount = 0
        for firstEntry in entries {
            for secondEntry in entries {
                pairCount += 1
                let label = "有历史组合 #\(pairCount)(\(firstEntry.rawValue) -> home -> \(secondEntry.rawValue) -> home)"

                // 第一步：推入 entryA 并校验双击去重与过期回调拦截。
                let firstPage = verifyWithHistoryEntry(
                    firstEntry,
                    recent: recent,
                    courses: courses,
                    on: root,
                    breadcrumbs: breadcrumbs,
                    label: "\(label) [首步]"
                )
                let generationBeforeReset1 = root.homeNavigation.navigationGeneration

                // 点底栏「首页」清空路径、复位高亮并递增逻辑代次。
                root.selectTab(.home)
                XCTAssertEqual(root.selection, .home)
                XCTAssertTrue(root.homeNavigation.path.isEmpty)
                XCTAssertTrue(root.homeNavigation.pushedPages.isEmpty)
                XCTAssertEqual(root.effectiveHighlightedTab, .home)
                XCTAssertEqual(root.homeNavigation.navigationGeneration, generationBeforeReset1 &+ 1)

                // 空根页重复点首页严格幂等，不递增代次也不多记 reset:home。
                let generationAfterReset1 = root.homeNavigation.navigationGeneration
                let resetCountBeforeIdempotent = breadcrumbs.items.filter { $0 == "reset:home" }.count
                root.homeNavigation.resetToRoot()
                XCTAssertEqual(root.homeNavigation.navigationGeneration, generationAfterReset1)
                XCTAssertEqual(breadcrumbs.items.filter { $0 == "reset:home" }.count, resetCountBeforeIdempotent)

                // 模拟旧代次出栈子页延迟回调 onAppear，必须全部拦截。
                root.homeNavigation.handleDestinationAppear(firstPage, for: generationBeforeReset1)
                root.homeNavigation.handleAppRouteAppear(.notebook, for: generationBeforeReset1)
                root.homeNavigation.handleLessonsRouteAppear(for: generationBeforeReset1)
                XCTAssertEqual(root.effectiveHighlightedTab, .home, "\(label)：旧代次延迟回调不得覆写 .home 高亮")

                // 第二步：推入 entryB，并用系统右滑手势 `syncPathCount(0)` 与 `selectTab(.home)` 交替验证退回根页。
                let secondPage = verifyWithHistoryEntry(
                    secondEntry,
                    recent: recent,
                    courses: courses,
                    on: root,
                    breadcrumbs: breadcrumbs,
                    label: "\(label) [次步]"
                )
                if pairCount.isMultiple(of: 2) {
                    // 偶数轮验证系统边缘右滑手势返回：path 弹出后 syncPathCount(0) 恢复 .home 高亮且不递增代次。
                    let generationBeforeSwipe = root.homeNavigation.navigationGeneration
                    root.homeNavigation.path.removeLast()
                    root.homeNavigation.syncPathCount(root.homeNavigation.path.count)
                    XCTAssertTrue(root.homeNavigation.pushedPages.isEmpty)
                    XCTAssertEqual(root.effectiveHighlightedTab, .home)
                    XCTAssertEqual(root.homeNavigation.navigationGeneration, generationBeforeSwipe)
                } else {
                    // 奇数轮验证点底栏「首页」重置回根页。
                    let generationBeforeReset2 = root.homeNavigation.navigationGeneration
                    root.selectTab(.home)
                    XCTAssertTrue(root.homeNavigation.path.isEmpty)
                    XCTAssertTrue(root.homeNavigation.pushedPages.isEmpty)
                    XCTAssertEqual(root.effectiveHighlightedTab, .home)
                    XCTAssertEqual(root.homeNavigation.navigationGeneration, generationBeforeReset2 &+ 1)
                    root.homeNavigation.handleDestinationAppear(secondPage, for: generationBeforeReset2)
                    XCTAssertEqual(root.effectiveHighlightedTab, .home)
                }
            }
        }

        XCTAssertEqual(pairCount, 16, "必须完整覆盖 4×4 = 16 组有序两两组合")

        // 脱敏保护断言：全部面包屑只允许静态脱敏路由名，绝不能泄漏课文 ID、课程 ID 或标题。
        let joined = breadcrumbs.items.joined(separator: "\n")
        XCTAssertFalse(joined.contains("20"), "脱敏面包屑不得包含课文 ID")
        XCTAssertFalse(joined.contains("7"), "脱敏面包屑不得包含课程 ID")
        XCTAssertFalse(joined.contains("测试课程"), "脱敏面包屑不得包含课程标题")
        XCTAssertFalse(joined.contains("测试课文"), "脱敏面包屑不得包含课文标题")
    }

    /// D.1-3：非首页 4 个 Tab（`.lessons` / `.me` / `.study` / `.chat`）的深层导航重置与幂等性，
    /// 以及首页多级栈（含 `AppRoute` 与 `LessonsRoute`）系统右滑逐层回退验证。
    func testNonHomeTabsDeepResetIdempotencyAndHomeMultiLevelBackSync() {
        let breadcrumbs = BreadcrumbRecorder()
        let root = RootTabNavigationState(initialTab: .home) { breadcrumbs.append($0) }
        let sampleCourse = LessonCourse(id: "course-9", title: "深层课程", description: "测试", lessonCount: 5, completedCount: 2)

        // 1. `.lessons` Tab：压入两级 LessonsRoute（课程目录 -> 课文正文）并展开搜索态。
        root.lessonsPath.append(LessonsRoute.course(sampleCourse))
        root.lessonsPath.append(LessonsRoute.lesson(lessonId: "lesson-99", courseId: sampleCourse.id, courseTitle: sampleCourse.title))
        root.setLessonsSearchActive(true)
        XCTAssertEqual(root.lessonsPath.count, 2)

        let lessonsVersionBeforeShowAll = root.lessonsResetVersion
        root.showAllCourses()
        XCTAssertEqual(root.selection, .lessons)
        XCTAssertTrue(root.lessonsPath.isEmpty, "showAllCourses 必须清空深层 lessonsPath")
        XCTAssertFalse(root.isLessonsSearchActive, "showAllCourses 必须同步复位搜索态")
        XCTAssertEqual(root.lessonsResetVersion, lessonsVersionBeforeShowAll + 1, "非空路径/搜索态重置应递增一次重置信号")
        XCTAssertEqual(breadcrumbs.last, "tab:lessons.allCourses")

        // 已在干净根页重复调用 showAllCourses() 与 selectTab(.lessons)：必须严格幂等，不重复递增重置信号。
        let lessonsVersionAtCleanRoot = root.lessonsResetVersion
        root.showAllCourses()
        root.selectTab(.lessons)
        XCTAssertEqual(root.lessonsResetVersion, lessonsVersionAtCleanRoot, "干净根页重复切入 .lessons 必须严格幂等")

        // 仅展开搜索栏（路径为空）时点击底栏「课文」也应触发一次收起信号，随后再次点击保持幂等。
        root.setLessonsSearchActive(true)
        root.selectTab(.lessons)
        XCTAssertEqual(root.lessonsResetVersion, lessonsVersionAtCleanRoot + 1)
        XCTAssertFalse(root.isLessonsSearchActive)
        root.selectTab(.lessons)
        XCTAssertEqual(root.lessonsResetVersion, lessonsVersionAtCleanRoot + 1)

        // 2. `.me` Tab：压入两级 AppRoute（学习历史 -> 生词本）并打开说明弹层。
        root.mePath.append(AppRoute.learningHistory)
        root.mePath.append(AppRoute.notebook)
        root.setMeNoticePresented(true)
        XCTAssertEqual(root.mePath.count, 2)

        let meVersionBeforeReset = root.meResetVersion
        root.selectTab(.me)
        XCTAssertEqual(root.selection, .me)
        XCTAssertTrue(root.mePath.isEmpty, "点底栏「我的」必须清空深层 mePath")
        XCTAssertFalse(root.isMeNoticePresented, "点底栏「我的」必须复位底部说明弹层态")
        XCTAssertEqual(root.meResetVersion, meVersionBeforeReset + 1)

        // 已在干净「我的」根页重复点击底栏「我的」：严格幂等。
        let meVersionAtCleanRoot = root.meResetVersion
        root.selectTab(.me)
        XCTAssertEqual(root.meResetVersion, meVersionAtCleanRoot, "干净根页重复点 .me 必须严格幂等")

        // 3. `.study` 与 `.chat` Tab：点底栏和「开始今日学习」正确递增清栈信号并保持选中 Tab 与首页栈清理。
        root.selectTab(.home)
        XCTAssertTrue(root.homeNavigation.push(.practice))
        var preparedTodayStudy = false
        let studyVersionBefore = root.studyResetVersion
        root.startTodayStudy { preparedTodayStudy = true }
        XCTAssertTrue(preparedTodayStudy, "startTodayStudy 应先执行业务准备闭包")
        XCTAssertEqual(root.selection, .study)
        XCTAssertTrue(root.homeNavigation.path.isEmpty, "切去学习页前应清理首页栈残留")
        XCTAssertEqual(root.studyResetVersion, studyVersionBefore + 1)

        root.selectTab(.study)
        XCTAssertEqual(root.selection, .study)
        XCTAssertEqual(root.studyResetVersion, studyVersionBefore + 2)

        let chatVersionBefore = root.chatResetVersion
        root.selectTab(.chat)
        XCTAssertEqual(root.selection, .chat)
        XCTAssertEqual(root.chatResetVersion, chatVersionBefore + 1)

        // 4. 首页多级栈：首页 -> 课程目录(.catalog) -> 课文(LessonsRoute) + 系统右滑逐层退回。
        root.selectTab(.home)
        XCTAssertTrue(root.homeNavigation.push(.catalog(sampleCourse.id)))
        XCTAssertEqual(root.effectiveHighlightedTab, .lessons)
        root.homeNavigation.path.append(
            LessonsRoute.lesson(lessonId: "lesson-99", courseId: sampleCourse.id, courseTitle: sampleCourse.title)
        )
        root.homeNavigation.handleLessonsRouteAppear(for: root.homeNavigation.navigationGeneration)
        XCTAssertEqual(root.homeNavigation.path.count, 2)
        XCTAssertEqual(root.effectiveHighlightedTab, .lessons)

        // 右滑退回课程目录，再右滑退回首页根页。
        root.homeNavigation.path.removeLast()
        root.homeNavigation.syncPathCount(root.homeNavigation.path.count)
        XCTAssertEqual(root.homeNavigation.pushedPages, [.catalog(sampleCourse.id)])
        XCTAssertEqual(root.effectiveHighlightedTab, .lessons)

        root.homeNavigation.path.removeLast()
        root.homeNavigation.syncPathCount(root.homeNavigation.path.count)
        XCTAssertTrue(root.homeNavigation.pushedPages.isEmpty)
        XCTAssertEqual(root.effectiveHighlightedTab, .home)

        // 脱敏校验：所有面包屑不含业务 ID 与中文课程名。
        let joined = breadcrumbs.items.joined(separator: "\n")
        XCTAssertFalse(joined.contains("course-9"))
        XCTAssertFalse(joined.contains("lesson-99"))
        XCTAssertFalse(joined.contains("深层课程"))
    }

    /// 最小化装配冒烟测试：
    /// 验证真实 `RootTabView` 与外部注入的 `RootTabNavigationState`、`HomeNavigationState`、`RootTabTestDriver`
    /// 可以正常装配进 `UIHostingController` 且初始状态干净。
    func testRootTabViewMinimalSmokeAssemblesWithRootAndHomeNavigationState() {
        let store = InMemoryTokenStore()
        let client = APIClient(tokenStore: store)
        let session = AuthSession(tokenStore: store, service: AuthService(client: client))
        let history = LessonHistoryStore()
        let homeNavigation = HomeNavigationState { _ in }
        let rootNavigation = RootTabNavigationState(initialTab: .home, homeNavigation: homeNavigation) { _ in }
        let driver = RootTabTestDriver()

        let rootView = RootTabView(
            service: StudyService(client: client),
            history: history,
            initialTab: .home,
            homeNavigation: homeNavigation,
            rootNavigation: rootNavigation,
            testDriver: driver
        )
        .environmentObject(session)

        let controller = UIHostingController(rootView: rootView)
        XCTAssertNotNil(controller.view, "RootTabView 宿主控制器应成功构建根视图")
        XCTAssertEqual(rootNavigation.selection, .home)
        XCTAssertTrue(homeNavigation.path.isEmpty)
        XCTAssertTrue(homeNavigation.pushedPages.isEmpty)
        XCTAssertEqual(homeNavigation.highlightedTab, .home)
        XCTAssertTrue(homeNavigation.isReadyForNavigation)
        XCTAssertFalse(driver.isReady, "未上屏前测试驱动器不应提前绑定")
    }

    // MARK: - 辅助断言

    /// 验证无本机阅读历史时点击单个快捷练习入口的完整状态转移。
    private func verifyNoHistoryEntry(
        _ entry: HubRoute,
        on root: RootTabNavigationState,
        breadcrumbs: BreadcrumbRecorder,
        label: String
    ) {
        let action = HomeRouteResolver.resolve(route: entry, recentHistory: nil)
        switch entry {
        case .reading, .listening:
            // 无本机阅读历史时，阅读与听力都必须回退到 showAllCourses() 并清空可能残留的 lessonsPath。
            XCTAssertEqual(action, .showAllCourses, "\(label)：无历史点击 \(entry.rawValue) 必须回退到 showAllCourses")
            root.lessonsPath.append(LessonsRoute.lesson(lessonId: "stale", courseId: "c1", courseTitle: "旧课"))
            let versionBefore = root.lessonsResetVersion
            XCTAssertTrue(root.performHomeRouteAction(action))
            XCTAssertEqual(root.selection, .lessons, "\(label)：应切换到 .lessons Tab")
            XCTAssertTrue(root.lessonsPath.isEmpty, "\(label)：应清空课文 Tab 残留路径")
            XCTAssertEqual(root.lessonsResetVersion, versionBefore + 1)
            XCTAssertTrue(root.homeNavigation.path.isEmpty, "\(label)：首页导航路径应保持为空")
            XCTAssertEqual(root.effectiveHighlightedTab, .lessons)
            XCTAssertEqual(breadcrumbs.last, "tab:lessons.allCourses")
        case .speaking:
            XCTAssertEqual(action, .push(.speaking, resetsDictationDraft: false))
            XCTAssertTrue(root.performHomeRouteAction(action))
            XCTAssertEqual(root.selection, .home)
            XCTAssertEqual(root.homeNavigation.pushedPages, [.speaking])
            XCTAssertEqual(root.effectiveHighlightedTab, .chat)
            XCTAssertEqual(breadcrumbs.last, "push:speaking")
            // 栈顶双击去重保护。
            XCTAssertFalse(root.performHomeRouteAction(action), "\(label)：双击同一入口必须被拦截")
        case .grammar:
            XCTAssertEqual(action, .push(.grammar, resetsDictationDraft: false))
            XCTAssertTrue(root.performHomeRouteAction(action))
            XCTAssertEqual(root.selection, .home)
            XCTAssertEqual(root.homeNavigation.pushedPages, [.grammar])
            XCTAssertEqual(root.effectiveHighlightedTab, .home)
            XCTAssertEqual(breadcrumbs.last, "push:grammar")
            XCTAssertFalse(root.performHomeRouteAction(action), "\(label)：双击同一入口必须被拦截")
        default:
            XCTFail("未覆盖的快捷入口：\(entry)")
        }
    }

    /// 验证有本机阅读历史时点击单个快捷练习入口的完整状态转移，并返回实际推入的 `HomePage`。
    @discardableResult
    private func verifyWithHistoryEntry(
        _ entry: HubRoute,
        recent: LessonHistoryEntry,
        courses: [LessonCourse],
        on root: RootTabNavigationState,
        breadcrumbs: BreadcrumbRecorder,
        label: String
    ) -> HomePage {
        let action = HomeRouteResolver.resolve(route: entry, recentHistory: recent, courses: courses)
        let expectedPage: HomePage
        let expectedTab: AppTab
        let expectedBreadcrumb: String
        let expectsDraftReset: Bool

        switch entry {
        case .reading:
            expectedPage = .reader(id: recent.id, course: recent.courseId, title: "测试课程", blind: false)
            expectedTab = .lessons
            expectedBreadcrumb = "push:reader"
            expectsDraftReset = true
        case .listening:
            expectedPage = .reader(id: recent.id, course: recent.courseId, title: "测试课程", blind: true)
            expectedTab = .lessons
            expectedBreadcrumb = "push:listening"
            expectsDraftReset = true
        case .speaking:
            expectedPage = .speaking
            expectedTab = .chat
            expectedBreadcrumb = "push:speaking"
            expectsDraftReset = false
        case .grammar:
            expectedPage = .grammar
            expectedTab = .home
            expectedBreadcrumb = "push:grammar"
            expectsDraftReset = false
        default:
            fatalError("未覆盖的快捷入口：\(entry)")
        }

        XCTAssertEqual(action, .push(expectedPage, resetsDictationDraft: expectsDraftReset), "\(label)：解析动作不匹配")

        var draftResetCount = 0
        let generationBeforePush = root.homeNavigation.navigationGeneration
        XCTAssertTrue(
            root.performHomeRouteAction(action, beforeReaderPush: { draftResetCount += 1 }),
            "\(label)：首次 push 应成功"
        )
        XCTAssertEqual(draftResetCount, expectsDraftReset ? 1 : 0, "\(label)：听写草稿重置时机必须与阅读/听力分支一致")
        XCTAssertEqual(root.selection, .home)
        XCTAssertEqual(root.homeNavigation.path.count, 1)
        XCTAssertEqual(root.homeNavigation.pushedPages, [expectedPage])
        XCTAssertEqual(root.effectiveHighlightedTab, expectedTab)
        XCTAssertEqual(root.homeNavigation.navigationGeneration, generationBeforePush)
        XCTAssertEqual(breadcrumbs.last, expectedBreadcrumb)

        // 双击去重保护：重复点击同一入口不得二次推入，也不得再次重置听写草稿或写入面包屑。
        let breadcrumbsBeforeDuplicate = breadcrumbs.count
        XCTAssertFalse(
            root.performHomeRouteAction(action, beforeReaderPush: { draftResetCount += 1 }),
            "\(label)：重复双击同一入口必须被拦截"
        )
        XCTAssertEqual(draftResetCount, expectsDraftReset ? 1 : 0, "\(label)：被拦截的双击不得误改听写草稿")
        XCTAssertEqual(breadcrumbs.count, breadcrumbsBeforeDuplicate)

        // 活跃代次栈顶 onAppear 维持正确高亮，非栈顶页面回调不得覆盖。
        let unrelated: HomePage = expectedPage == .speaking ? .grammar : .speaking
        root.homeNavigation.handleDestinationAppear(expectedPage, for: generationBeforePush)
        XCTAssertEqual(root.effectiveHighlightedTab, expectedTab)
        root.homeNavigation.handleDestinationAppear(unrelated, for: generationBeforePush)
        XCTAssertEqual(root.effectiveHighlightedTab, expectedTab)

        return expectedPage
    }
}

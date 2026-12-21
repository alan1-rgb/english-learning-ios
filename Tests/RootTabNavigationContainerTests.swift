import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 模拟器真实 UIKit 容器结构回归测试（对应修复计划 D.2 节）：
/// 采用离线同步 `MockURLProtocol` + 真实 `UIWindow` 托管 `RootTabView`，绝不轮询任何业务接口计数，
/// 从底层 UIKit 控制器树直接校验核心不变量：
/// 1. 复现本次真机闪退路径（`showAllCourses() -> selectTab(.home) -> showAllCourses()`）连续 3 轮，
///    每步强制 `window.layoutIfNeeded()` 触发 `-[UINavigationBar layoutSubviews]`；
/// 2. 复现高危同构路径（`selectTab(.me) -> selectTab(.home) -> selectTab(.me)`）连续 3 轮，并遍历全部 5 个 Tab；
/// 3. 覆盖无历史与有历史下 4 个快捷练习入口代表性两两组合；
/// 4. 严格断言每个 Tab 槽位内的 `UINavigationController` 与 `UINavigationBar` 的 `ObjectIdentifier`
///    在多轮切换后始终为同一个实例（从未因 `.id(UUID)` 被销毁重建），且全树绝不存在嵌套的 `UINavigationController`。
@MainActor
final class RootTabNavigationContainerTests: XCTestCase {
    /// 记录单个 Tab 槽位底层 UIKit 导航容器的唯一身份（控制器对象地址 + 导航栏对象地址）。
    private struct NavigationContainerIdentity: Equatable {
        let navigationControllerID: ObjectIdentifier
        let navigationBarID: ObjectIdentifier
    }

    /// 核心复现场景 1（无本机阅读历史）：
    /// 连续 3 轮执行真机必现闪退路径 `showAllCourses() -> selectTab(.home) -> showAllCourses()`，
    /// 以及高危同构路径 `selectTab(.me) -> selectTab(.home) -> selectTab(.me)` 与全 5 Tab 轮切，
    /// 断言全部 5 个 Tab 的 `UINavigationController` 与 `UINavigationBar` 实例身份永久唯一、绝不重建、绝不嵌套。
    func testNoHistoryTabSwitchesPreserveUniqueNavigationControllerAndBarIdentityAcrossAllTabs() async throws {
        let fixture = try makeOfflineRootTabFixture(withLessonHistory: false)
        defer { fixture.tearDown() }

        let tabBarController = try await waitForReadyContainer(fixture)
        var recordedIdentities: [AppTab: NavigationContainerIdentity] = [:]

        // 首次记录首页 Tab 身份。
        try recordOrAssertIdentity(for: .home, in: tabBarController, window: fixture.window, recorded: &recordedIdentities)

        // 1. 复现本次真机闪退主路径：听力(无历史)->showAllCourses -> 点底栏首页 -> 阅读(无历史)->showAllCourses，连续 3 轮。
        for round in 1...3 {
            fixture.driver.showAllCourses()
            try await waitUntilSelectedTab(.lessons, fixture: fixture, tabBarController: tabBarController)
            try recordOrAssertIdentity(
                for: .lessons,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "无历史主路径第 \(round) 轮首次 showAllCourses"
            )

            fixture.driver.selectTab(.home)
            try await waitUntilSelectedTab(.home, fixture: fixture, tabBarController: tabBarController)
            try recordOrAssertIdentity(
                for: .home,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "无历史主路径第 \(round) 轮切回首页"
            )

            fixture.driver.showAllCourses()
            try await waitUntilSelectedTab(.lessons, fixture: fixture, tabBarController: tabBarController)
            try recordOrAssertIdentity(
                for: .lessons,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "无历史主路径第 \(round) 轮二次 showAllCourses"
            )

            fixture.driver.selectTab(.home)
            try await waitUntilSelectedTab(.home, fixture: fixture, tabBarController: tabBarController)
        }

        // 2. 复现高危同构路径（.me 同样是顶层 NavigationStack + 大标题可见导航栏），连续 3 轮。
        for round in 1...3 {
            fixture.driver.selectTab(.me)
            try await waitUntilSelectedTab(.me, fixture: fixture, tabBarController: tabBarController)
            try recordOrAssertIdentity(
                for: .me,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "同构路径第 \(round) 轮切入 .me"
            )

            fixture.driver.selectTab(.home)
            try await waitUntilSelectedTab(.home, fixture: fixture, tabBarController: tabBarController)
            try recordOrAssertIdentity(
                for: .home,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "同构路径第 \(round) 轮切回 .home"
            )

            fixture.driver.selectTab(.me)
            try await waitUntilSelectedTab(.me, fixture: fixture, tabBarController: tabBarController)
            try recordOrAssertIdentity(
                for: .me,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "同构路径第 \(round) 轮再次切入 .me"
            )
        }

        // 3. 覆盖剩余 Tab（.study / .chat）及无历史下跨 Tab 与首页栈的代表性两两组合：
        //    口语(首页栈) -> 首页 -> 阅读(showAllCourses) -> 首页 -> 语法(首页栈) -> 单词 -> 聊天 -> 我的 -> 课文 -> 首页。
        let rootNavigation = try XCTUnwrap(fixture.driver.rootNavigation)
        fixture.driver.selectTab(.home)
        try await waitUntilSelectedTab(.home, fixture: fixture, tabBarController: tabBarController)

        // 推入口语页再回首页，再触发 showAllCourses，再回首页推入语法页再回首页。
        XCTAssertTrue(rootNavigation.performHomeRouteAction(HomeRouteResolver.resolve(route: .speaking, recentHistory: nil)))
        try await waitUntilHomeStackDepth(2, in: tabBarController, window: fixture.window)
        try recordOrAssertIdentity(for: .home, in: tabBarController, window: fixture.window, recorded: &recordedIdentities, context: "无历史推入口语")

        fixture.driver.selectTab(.home)
        try await waitUntilSelectedTab(.home, fixture: fixture, tabBarController: tabBarController)
        try await waitUntilHomeStackDepth(1, in: tabBarController, window: fixture.window)
        try recordOrAssertIdentity(for: .home, in: tabBarController, window: fixture.window, recorded: &recordedIdentities, context: "口语回首页")

        XCTAssertTrue(rootNavigation.performHomeRouteAction(HomeRouteResolver.resolve(route: .reading, recentHistory: nil)))
        try await waitUntilSelectedTab(.lessons, fixture: fixture, tabBarController: tabBarController)
        try recordOrAssertIdentity(for: .lessons, in: tabBarController, window: fixture.window, recorded: &recordedIdentities, context: "口语后点阅读回退课文")

        fixture.driver.selectTab(.home)
        try await waitUntilSelectedTab(.home, fixture: fixture, tabBarController: tabBarController)
        XCTAssertTrue(rootNavigation.performHomeRouteAction(HomeRouteResolver.resolve(route: .grammar, recentHistory: nil)))
        try await waitUntilHomeStackDepth(2, in: tabBarController, window: fixture.window)
        try recordOrAssertIdentity(for: .home, in: tabBarController, window: fixture.window, recorded: &recordedIdentities, context: "阅读后点语法")

        // 遍历全部 5 个 Tab 两次，确保 .study 与 .chat 同样永不重建且无嵌套。
        let fullCycle: [AppTab] = [.study, .chat, .lessons, .me, .home, .study, .chat, .lessons, .me, .home]
        for (step, tab) in fullCycle.enumerated() {
            fixture.driver.selectTab(tab)
            try await waitUntilSelectedTab(tab, fixture: fixture, tabBarController: tabBarController)
            try recordOrAssertIdentity(
                for: tab,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "全站 5 Tab 轮切第 \(step + 1) 步(\(tab.rawValue))"
            )
        }

        // 确认 5 个 Tab 全部都被实际激活并验证过，且彼此持有独立唯一的导航容器实例。
        XCTAssertEqual(Set(recordedIdentities.keys), Set(AppTab.allCases), "必须验证全部 5 个 Tab 槽位")
        let uniqueNavControllerIDs = Set(recordedIdentities.values.map(\.navigationControllerID))
        let uniqueNavBarIDs = Set(recordedIdentities.values.map(\.navigationBarID))
        XCTAssertEqual(uniqueNavControllerIDs.count, AppTab.allCases.count, "5 个 Tab 应各自拥有独立 UINavigationController")
        XCTAssertEqual(uniqueNavBarIDs.count, AppTab.allCases.count, "5 个 Tab 应各自拥有独立 UINavigationBar")
    }

    /// 核心复现场景 2（有本机阅读历史）：
    /// 覆盖 4 个快捷练习入口代表性两两组合（听力 -> 阅读 -> 口语 -> 语法 -> 听力）在真实 `UIWindow` 容器下的
    /// push / 清空 path / 强制布局，每步等待 `UINavigationController` 栈深与转场提交稳定，
    /// 断言 `.home` 底层 `UINavigationController` 与 `UINavigationBar` 身份永不重建，且绝不存在嵌套导航控制器。
    func testWithHistoryQuickEntryTransitionsPreserveSingleHomeNavigationStackIdentity() async throws {
        let fixture = try makeOfflineRootTabFixture(withLessonHistory: true)
        defer { fixture.tearDown() }

        let tabBarController = try await waitForReadyContainer(fixture)
        let rootNavigation = try XCTUnwrap(fixture.driver.rootNavigation)
        let recent = try XCTUnwrap(fixture.history.entries.first)
        var recordedIdentities: [AppTab: NavigationContainerIdentity] = [:]

        try recordOrAssertIdentity(for: .home, in: tabBarController, window: fixture.window, recorded: &recordedIdentities)

        // 代表性两两组合序列：覆盖 听力->阅读、阅读->口语、口语->语法、语法->听力 四类跨入口组合。
        let sequence: [HubRoute] = [.listening, .reading, .speaking, .grammar, .listening]
        for (index, route) in sequence.enumerated() {
            let action = HomeRouteResolver.resolve(route: route, recentHistory: recent)
            XCTAssertTrue(rootNavigation.performHomeRouteAction(action), "第 \(index + 1) 步推入 \(route.rawValue) 应成功")
            // 等待底层 UINavigationController 真正完成压栈并结束 push 转场，避免 0.01ms 内打断进行中的转场动画。
            try await waitUntilHomeStackDepth(2, in: tabBarController, window: fixture.window)
            try recordOrAssertIdentity(
                for: .home,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "有历史第 \(index + 1) 步推入 \(route.rawValue)"
            )

            // 回到首页根页并等待栈深真正弹回 1 且转场结束，断言 UINavigationController / UINavigationBar 未被重建。
            fixture.driver.selectTab(.home)
            try await waitUntilSelectedTab(.home, fixture: fixture, tabBarController: tabBarController)
            try await waitUntilHomeStackDepth(1, in: tabBarController, window: fixture.window)
            XCTAssertTrue(rootNavigation.homeNavigation.path.isEmpty)
            XCTAssertEqual(rootNavigation.effectiveHighlightedTab, .home)
            try recordOrAssertIdentity(
                for: .home,
                in: tabBarController,
                window: fixture.window,
                recorded: &recordedIdentities,
                context: "有历史第 \(index + 1) 步(\(route.rawValue))返回首页"
            )
        }
    }

    // MARK: - 离线宿主夹具与结构断言工具

    /// 测试类级常驻离线 URLSession（统一经由 `MockURLProtocol` 拦截，绝不触碰真实网络）：
    /// 不在单个测试用例结束时调用 `invalidateAndCancel()`，避免 `UIWindow` 刚拆除时
    /// SwiftUI 子视图尚未退场的异步 `.task` 发起请求命中已失效 session 而抛出 `NSGenericException`。
    private static let sharedOfflineSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    private final class OfflineRootTabFixture {
        let host: String
        let history: LessonHistoryStore
        let driver: RootTabTestDriver
        let window: UIWindow
        let controller: UIHostingController<AnyView>
        let suiteName: String?

        init(
            host: String,
            history: LessonHistoryStore,
            driver: RootTabTestDriver,
            window: UIWindow,
            controller: UIHostingController<AnyView>,
            suiteName: String?
        ) {
            self.host = host
            self.history = history
            self.driver = driver
            self.window = window
            self.controller = controller
            self.suiteName = suiteName
        }

        @MainActor
        func tearDown() {
            // 先移除窗口根视图以触发 SwiftUI 视图树及其 `.task` 的正常取消与卸载；
            // 保留常驻离线 session 有效，即使有极晚到达的异步任务也只会收到普通 URLError 而不会崩溃。
            window.isHidden = true
            window.rootViewController = nil
            MockURLProtocol.unregister(host: host)
            if let suiteName {
                UserDefaults.standard.removePersistentDomain(forName: suiteName)
            }
        }
    }

    /// 构造完全离线的真实 `RootTabView` 宿主：
    /// 所有网络请求均经由 `MockURLProtocol` 立即同步返回合法静态空 JSON，杜绝外部网络和轮询超时。
    private func makeOfflineRootTabFixture(withLessonHistory: Bool) throws -> OfflineRootTabFixture {
        let host = "\(UUID().uuidString.lowercased()).container-test.invalid"
        let baseURL = try XCTUnwrap(URL(string: "https://\(host)"))
        MockURLProtocol.register(host: host) { request in
            let path = request.url?.path ?? ""
            let payload: Data
            if path.hasSuffix("/courses") || (path.contains("/lessons") && !path.contains("/progress")) {
                payload = Data(#"{"items":[],"nextAfterId":null}"#.utf8)
            } else if path.hasSuffix("/conversations") {
                payload = Data("[]".utf8)
            } else if path.hasSuffix("/capabilities") {
                payload = Data(#"{"configured":false}"#.utf8)
            } else {
                payload = Data("{}".utf8)
            }
            return MockHTTPResponse(statusCode: 200, chunks: [payload])
        }

        let tokenStore = InMemoryTokenStore(token: "container-test-token")
        let client = APIClient(
            tokenStore: tokenStore,
            session: Self.sharedOfflineSession,
            baseURL: baseURL,
            notificationCenter: NotificationCenter(),
            sessionContext: SessionContext()
        )
        let session = AuthSession(tokenStore: tokenStore, service: AuthService(client: client))

        let suiteName = "RootTabNavigationContainerTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let history = LessonHistoryStore(defaults: defaults, origin: "https://container-test.invalid")
        if withLessonHistory {
            history.activate(username: "container-user", token: "container-test-token")
            let lesson = LessonDetail(
                id: "lesson-101",
                courseId: "course-1",
                title: "Container Test Lesson",
                version: 1,
                sentences: [],
                progress: nil
            )
            history.record(lesson, generation: history.generation)
        }

        let driver = RootTabTestDriver()
        let rootView = AnyView(
            RootTabView(
                service: StudyService(client: client),
                history: history,
                initialTab: .home,
                testDriver: driver
            )
            .environmentObject(session)
        )
        let controller = UIHostingController(rootView: rootView)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()

        return OfflineRootTabFixture(
            host: host,
            history: history,
            driver: driver,
            window: window,
            controller: controller,
            suiteName: suiteName
        )
    }

    /// 等待 `RootTabView` 首帧挂载完成、`RootTabTestDriver` 绑定就绪并且找到底层 `UITabBarController`。
    private func waitForReadyContainer(_ fixture: OfflineRootTabFixture) async throws -> UITabBarController {
        for _ in 0..<100 {
            fixture.window.layoutIfNeeded()
            if fixture.driver.isReady,
               let tabBarController = findTabBarController(in: fixture.controller),
               let selected = tabBarController.selectedViewController,
               !navigationControllers(in: selected).isEmpty {
                return tabBarController
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("RootTabView 未在时限内完成 UITabBarController 挂载")
        throw CancellationError()
    }

    /// 切换 Tab 后等待 `UITabBarController` 真正切到目标槽位下标并将对应 `UINavigationController` 提交到位，
    /// 随后强制执行一帧布局，确保 `-[UINavigationBar layoutSubviews]` 真实运行。
    private func waitUntilSelectedTab(
        _ expectedTab: AppTab,
        fixture: OfflineRootTabFixture,
        tabBarController: UITabBarController
    ) async throws {
        let expectedIndex = try XCTUnwrap(AppTab.allCases.firstIndex(of: expectedTab))
        // 先让出主线程一个调度拍，让 SwiftUI 将本次同步状态变更提交给底层 UITabBarController。
        await Task.yield()
        for _ in 0..<100 {
            fixture.window.layoutIfNeeded()
            if fixture.driver.currentTab == expectedTab,
               tabBarController.selectedIndex == expectedIndex,
               let selected = tabBarController.selectedViewController,
               !navigationControllers(in: selected).isEmpty {
                selected.view.setNeedsLayout()
                fixture.window.layoutIfNeeded()
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("切换到 Tab \(expectedTab.rawValue)（预期下标 \(expectedIndex)，实际下标 \(tabBarController.selectedIndex)）后未在时限内完成容器提交")
        throw CancellationError()
    }

    /// 等待 `.home` 槽位底层 `UINavigationController` 真正到达预期页面深度且当前没有进行中的 UIKit 转场动画。
    /// 这样既能验证子页真实完成 push/pop，也避免在 0.01ms 内反复打断进行中的 UIKit 转场事务。
    private func waitUntilHomeStackDepth(
        _ expectedDepth: Int,
        in tabBarController: UITabBarController,
        window: UIWindow
    ) async throws {
        await Task.yield()
        for _ in 0..<150 {
            window.layoutIfNeeded()
            if let selected = tabBarController.selectedViewController,
               let navController = navigationControllers(in: selected).first,
               navController.viewControllers.count == expectedDepth,
               navController.transitionCoordinator == nil {
                navController.navigationBar.setNeedsLayout()
                navController.navigationBar.layoutIfNeeded()
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let actualDepth = tabBarController.selectedViewController
            .flatMap { navigationControllers(in: $0).first?.viewControllers.count }
        XCTFail("首页 UINavigationController 未在时限内到达预期深度 \(expectedDepth)（当前深度：\(String(describing: actualDepth))）")
        throw CancellationError()
    }

    /// 校验当前选中 Tab 槽位的核心结构不变量：
    /// 1. `UITabBarController.selectedIndex` 与预期 Tab 一致；
    /// 2. 该槽位下有且仅有 1 个 `UINavigationController`；
    /// 3. 该 `UINavigationController` 的所有后代子控制器中绝不包含嵌套的 `UINavigationController`；
    /// 4. 该 `UINavigationController` 与其 `navigationBar` 的 `ObjectIdentifier` 必须与首次记录完全一致（永不重建）。
    private func recordOrAssertIdentity(
        for tab: AppTab,
        in tabBarController: UITabBarController,
        window: UIWindow,
        recorded: inout [AppTab: NavigationContainerIdentity],
        context: String = ""
    ) throws {
        window.layoutIfNeeded()
        let expectedIndex = try XCTUnwrap(AppTab.allCases.firstIndex(of: tab))
        XCTAssertEqual(
            tabBarController.selectedIndex,
            expectedIndex,
            "\(context)：UITabBarController 当前选中槽位应为 \(tab.rawValue)(下标 \(expectedIndex))"
        )
        let selected = try XCTUnwrap(tabBarController.selectedViewController, "\(context)：selectedViewController 不应为空")
        let navControllers = navigationControllers(in: selected)
        XCTAssertEqual(
            navControllers.count,
            1,
            "\(context)：Tab \(tab.rawValue) 槽位下必须有且仅有 1 个 UINavigationController，实际为 \(navControllers.count)"
        )

        let navController = try XCTUnwrap(navControllers.first)
        // 显式强制导航栏执行 layoutSubviews，覆盖真机崩溃的真实触发入口。
        navController.navigationBar.setNeedsLayout()
        navController.navigationBar.layoutIfNeeded()

        // 检查导航控制器后代树中绝无嵌套的 UINavigationController。
        let nested = navController.children.flatMap { navigationControllers(in: $0) }
        XCTAssertTrue(
            nested.isEmpty,
            "\(context)：Tab \(tab.rawValue) 的 UINavigationController 内部不得嵌套其他 UINavigationController（发现 \(nested.count) 个）"
        )

        let identity = NavigationContainerIdentity(
            navigationControllerID: ObjectIdentifier(navController),
            navigationBarID: ObjectIdentifier(navController.navigationBar)
        )
        if let existing = recorded[tab] {
            XCTAssertEqual(
                identity.navigationControllerID,
                existing.navigationControllerID,
                "\(context)：Tab \(tab.rawValue) 的 UINavigationController 被重建（ObjectIdentifier 变化），存在双导航栏闪退风险"
            )
            XCTAssertEqual(
                identity.navigationBarID,
                existing.navigationBarID,
                "\(context)：Tab \(tab.rawValue) 的 UINavigationBar 被重建（ObjectIdentifier 变化），存在双导航栏闪退风险"
            )
        } else {
            recorded[tab] = identity
        }
    }

    /// 递归查找根控制器子树中的首个 `UITabBarController`。
    private func findTabBarController(in controller: UIViewController) -> UITabBarController? {
        if let tabBar = controller as? UITabBarController {
            return tabBar
        }
        for child in controller.children {
            if let found = findTabBarController(in: child) {
                return found
            }
        }
        return nil
    }

    /// 递归收集控制器自身及其所有直接/间接子控制器中的全部 `UINavigationController`（不跨模态弹层）。
    private func navigationControllers(in controller: UIViewController) -> [UINavigationController] {
        var result: [UINavigationController] = []
        if let nav = controller as? UINavigationController {
            result.append(nav)
        }
        for child in controller.children {
            result.append(contentsOf: navigationControllers(in: child))
        }
        return result
    }
}

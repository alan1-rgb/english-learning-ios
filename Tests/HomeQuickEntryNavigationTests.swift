import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 真实 `RootTabView` + `NavigationStack` + `UIWindowScene` 端到端导航回归测试：
/// 复现真机闪退路径（首页快捷练习四入口 -> 点击底部“首页”Tab 回首页 -> 再次进入同一入口或不同入口），
/// 验证：
/// 1. 连续多轮 push / reset / re-push 不发生崩溃或状态撕裂；
/// 2. 第二次进入子页面后目标页网络请求正常发出（证明页面真正重新挂载并加载）；
/// 3. `HomeView` 持有的课程缓存（`@StateObject`）在重置内部 `NavigationStack` 后未被误销毁重拉；
/// 4. 无阅读历史场景下 `showAllCourses()` 切去课文 Tab 后首页栈无残留，回首页再进快捷练习正常。
@MainActor
final class HomeQuickEntryNavigationTests: XCTestCase {
    func testRepeatedQuickEntryPushResetAndReentryWithReadingHistoryPreservesHomeState() async throws {
        let suite = "HomeQuickEntryNavigationTests.history.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = try QuickEntryMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let (client, session, history) = makeAuthenticatedEnvironment(harness: harness, defaults: defaults)

        // 预先写入一条本机阅读历史，模拟“有阅读历史”的真机账号状态。
        let seededLesson = try server.decodedLessonDetail()
        LessonsService(client: client, history: history).recordOpened(seededLesson)
        XCTAssertEqual(history.entries.first?.id, "20")

        let homeNavigation = HomeNavigationState { _ in }
        let driver = RootTabTestDriver()
        let window = try hostRootTabView(
            client: client,
            session: session,
            history: history,
            homeNavigation: homeNavigation,
            driver: driver
        )
        defer { tearDown(window: window) }

        // 等待首页首次加载完成（今日队列、课程目录、最近课文预览及初始 NavigationStack 挂载均已就绪）。
        try await waitUntil(window, stage: "首页首次加载与驱动器就绪", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            driver.isReady &&
                homeNavigation.mountedStackID == homeNavigation.stackID &&
                server.requestCount(for: "/api/v1/study/queue") >= 1 &&
                server.requestCount(for: "/api/v1/courses") >= 1 &&
                server.requestCount(for: "/api/v1/lessons/20") >= 1
        }
        let baselineCourseRequests = server.requestCount(for: "/api/v1/courses")
        let baselineQueueRequests = server.requestCount(for: "/api/v1/study/queue")

        let readerPage = HomePage.reader(id: "20", course: "7", title: "测试课程", blind: false)
        let listeningPage = HomePage.reader(id: "20", course: "7", title: "测试课程", blind: true)

        // 连续执行 3 轮真机复现闭环：口语 -> 回首页 -> 口语 -> 回首页 -> 语法 -> 回首页 -> 阅读 -> 回首页 -> 听力 -> 回首页。
        for round in 1...3 {
            // 1. 进入「口语」-> 点击底部「首页」Tab 重置 -> 等新 NavigationStack 挂载就绪 -> 再次进入「口语」。
            for attempt in 1...2 {
                let beforeSpeaking = server.requestCount(for: "/api/v1/speaking-tasks")
                XCTAssertTrue(homeNavigation.push(.speaking), "第 \(round) 轮第 \(attempt) 次推入口语应成功")
                try await waitUntil(window, stage: "第 \(round) 轮第 \(attempt) 次口语页加载", context: {
                    self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
                }) {
                    server.requestCount(for: "/api/v1/speaking-tasks") > beforeSpeaking
                }
                try await resetToHomeAndWaitUntilReady(
                    window: window,
                    homeNavigation: homeNavigation,
                    driver: driver,
                    server: server,
                    stage: "第 \(round) 轮第 \(attempt) 次口语返回首页并重建栈就绪"
                )
            }

            // 2. 进入「语法」-> 点击底部「首页」Tab 重置并等待新栈就绪。
            let beforeGrammar = server.requestCount(for: "/api/v1/grammar-points")
            XCTAssertTrue(homeNavigation.push(.grammar), "第 \(round) 轮推入语法应成功")
            try await waitUntil(window, stage: "第 \(round) 轮语法页加载", context: {
                self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
            }) {
                server.requestCount(for: "/api/v1/grammar-points") > beforeGrammar
            }
            try await resetToHomeAndWaitUntilReady(
                window: window,
                homeNavigation: homeNavigation,
                driver: driver,
                server: server,
                stage: "第 \(round) 轮语法返回首页并重建栈就绪"
            )

            // 3. 进入「阅读」-> 点击底部「首页」Tab 重置并等待新栈就绪。
            let beforeReader = server.requestCount(for: "/api/v1/lessons/20")
            XCTAssertTrue(homeNavigation.push(readerPage), "第 \(round) 轮推入阅读应成功")
            try await waitUntil(window, stage: "第 \(round) 轮阅读页加载", context: {
                self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
            }) {
                server.requestCount(for: "/api/v1/lessons/20") > beforeReader
            }
            try await resetToHomeAndWaitUntilReady(
                window: window,
                homeNavigation: homeNavigation,
                driver: driver,
                server: server,
                stage: "第 \(round) 轮阅读返回首页并重建栈就绪"
            )

            // 4. 进入「听力（盲听）」-> 点击底部「首页」Tab 重置并等待新栈就绪。
            let beforeListening = server.requestCount(for: "/api/v1/lessons/20")
            XCTAssertTrue(homeNavigation.push(listeningPage), "第 \(round) 轮推入听力应成功")
            try await waitUntil(window, stage: "第 \(round) 轮听力页加载", context: {
                self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
            }) {
                server.requestCount(for: "/api/v1/lessons/20") > beforeListening
            }
            try await resetToHomeAndWaitUntilReady(
                window: window,
                homeNavigation: homeNavigation,
                driver: driver,
                server: server,
                stage: "第 \(round) 轮听力返回首页并重建栈就绪"
            )
        }

        // 核心保护断言：多轮重建 HomeView 内部 NavigationStack 后，
        // HomeView 本身及其 @StateObject 课程列表/今日模型未被销毁，也未触发多余的全量重拉。
        XCTAssertEqual(
            server.requestCount(for: "/api/v1/courses"),
            baselineCourseRequests,
            "重置首页内部 NavigationStack 不得销毁 HomeView 的课程 @StateObject 或重复拉取课程目录"
        )
        XCTAssertEqual(
            server.requestCount(for: "/api/v1/study/queue"),
            baselineQueueRequests,
            "重置首页内部 NavigationStack 不得触发首页今日计划重复加载"
        )
    }

    func testShowAllCoursesWithoutHistoryClearsHomeStackAndAllowsReentryAfterTabReturn() async throws {
        let suite = "HomeQuickEntryNavigationTests.noHistory.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let server = try QuickEntryMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let (client, session, history) = makeAuthenticatedEnvironment(harness: harness, defaults: defaults)
        XCTAssertTrue(history.entries.isEmpty, "本用例覆盖无阅读历史的账号状态")

        let homeNavigation = HomeNavigationState { _ in }
        let driver = RootTabTestDriver()
        let window = try hostRootTabView(
            client: client,
            session: session,
            history: history,
            homeNavigation: homeNavigation,
            driver: driver
        )
        defer { tearDown(window: window) }

        try await waitUntil(window, stage: "无历史场景首页就绪", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            driver.isReady &&
                homeNavigation.mountedStackID == homeNavigation.stackID &&
                server.requestCount(for: "/api/v1/courses") >= 1
        }

        // 模拟无阅读历史时：首页 -> 练习中心(.practice) -> 点击“阅读/听力”触发 showAllCourses() 切到 .lessons Tab。
        XCTAssertTrue(homeNavigation.push(.practice))
        XCTAssertEqual(homeNavigation.pushedPages, [.practice])

        let stackBeforeCourses = homeNavigation.stackID
        driver.showAllCourses()
        try await waitUntil(window, stage: "showAllCourses 切去课文 Tab 并清理首页栈", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            driver.currentTab == .lessons &&
                homeNavigation.path.isEmpty &&
                homeNavigation.pushedPages.isEmpty &&
                homeNavigation.highlightedTab == .home &&
                homeNavigation.stackID != stackBeforeCourses
        }
        // 给 SwiftUI 一帧提交 Tab 切去 .lessons 的布局更新。
        try await Task.sleep(nanoseconds: 50_000_000)

        // 从 .lessons Tab 点底部「首页」Tab 切回 .home：此时首页栈已干净，属于幂等切回，等待新栈在首页完成挂载。
        let stackOnLessons = homeNavigation.stackID
        driver.selectTab(.home)
        try await waitUntil(window, stage: "从课文 Tab 切回首页并完成新栈挂载", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            driver.currentTab == .home &&
                homeNavigation.path.isEmpty &&
                homeNavigation.mountedStackID == homeNavigation.stackID
        }
        XCTAssertEqual(homeNavigation.stackID, stackOnLessons, "首页栈已清理完毕，切回首页时不应再次多余重建")

        // 回到首页后再次进入「口语」与「语法」，验证页面仍可正常推入并加载数据。
        let beforeSpeaking = server.requestCount(for: "/api/v1/speaking-tasks")
        XCTAssertTrue(homeNavigation.push(.speaking))
        try await waitUntil(window, stage: "切回首页后二次进入口语", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            server.requestCount(for: "/api/v1/speaking-tasks") > beforeSpeaking
        }

        // 从首页栈的「口语」跨 Tab 切去「聊天」再切回「首页」，再进「语法」，覆盖 UITabBarController 跨 Tab 回归路径。
        driver.selectTab(.chat)
        try await waitUntil(window, stage: "切去聊天 Tab", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            driver.currentTab == .chat && homeNavigation.path.isEmpty
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        driver.selectTab(.home)
        try await waitUntil(window, stage: "从聊天 Tab 切回首页并完成新栈挂载", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            driver.currentTab == .home &&
                homeNavigation.path.isEmpty &&
                homeNavigation.pushedPages.isEmpty &&
                homeNavigation.highlightedTab == .home &&
                homeNavigation.mountedStackID == homeNavigation.stackID
        }

        let beforeGrammar = server.requestCount(for: "/api/v1/grammar-points")
        XCTAssertTrue(homeNavigation.push(.grammar))
        try await waitUntil(window, stage: "跨 Tab 返回后进入语法页", context: {
            self.diagnosticSummary(homeNavigation: homeNavigation, driver: driver, server: server)
        }) {
            server.requestCount(for: "/api/v1/grammar-points") > beforeGrammar
        }
    }

    // MARK: - 测试宿主与等待辅助

    /// 模拟用户点击底部“首页”Tab 重置导航栈，并等待新 `NavigationStack` 完整挂载就绪：
    /// 同时验证当前选中 Tab、路径清空、镜像栈清空、底栏高亮复位 `.home`、栈代次已更新且新栈已完成挂载。
    private func resetToHomeAndWaitUntilReady(
        window: UIWindow,
        homeNavigation: HomeNavigationState,
        driver: RootTabTestDriver,
        server: QuickEntryMockServer,
        stage: String
    ) async throws {
        let stackBeforeReset = homeNavigation.stackID
        driver.selectTab(.home)
        try await waitUntil(window, stage: stage, context: {
            self.diagnosticSummary(
                homeNavigation: homeNavigation,
                driver: driver,
                server: server,
                stackBeforeReset: stackBeforeReset
            )
        }) {
            driver.currentTab == .home &&
                homeNavigation.path.isEmpty &&
                homeNavigation.pushedPages.isEmpty &&
                homeNavigation.highlightedTab == .home &&
                homeNavigation.stackID != stackBeforeReset &&
                homeNavigation.mountedStackID == homeNavigation.stackID &&
                homeNavigation.isReadyForNavigation
        }
    }

    private func diagnosticSummary(
        homeNavigation: HomeNavigationState,
        driver: RootTabTestDriver,
        server: QuickEntryMockServer,
        stackBeforeReset: UUID? = nil
    ) -> String {
        let stackChanged = stackBeforeReset.map { homeNavigation.stackID != $0 }.map(String.init) ?? "n/a"
        return "tab=\(String(describing: driver.currentTab)) highlighted=\(homeNavigation.highlightedTab.rawValue) pathCount=\(homeNavigation.path.count) pushed=\(homeNavigation.pushedPages.count) stackChanged=\(stackChanged) stackReady=\(homeNavigation.mountedStackID == homeNavigation.stackID) ready=\(homeNavigation.isReadyForNavigation) speaking=\(server.requestCount(for: "/api/v1/speaking-tasks")) grammar=\(server.requestCount(for: "/api/v1/grammar-points")) lesson=\(server.requestCount(for: "/api/v1/lessons/20"))"
    }

    private func makeAuthenticatedEnvironment(
        harness: NetworkTestHarness,
        defaults: UserDefaults
    ) -> (APIClient, AuthSession, LessonHistoryStore) {
        let store = InMemoryTokenStore(token: "quick-entry-test-token")
        let baseURL = harness.baseURL.deletingLastPathComponent().deletingLastPathComponent()
        let client = APIClient(
            tokenStore: store,
            session: harness.session,
            baseURL: baseURL,
            notificationCenter: NotificationCenter(),
            sessionContext: SessionContext()
        )
        let session = AuthSession(tokenStore: store, service: AuthService(client: client))
        let history = LessonHistoryStore(defaults: defaults)
        history.activate(username: "nav-tester", token: "quick-entry-test-token")
        return (client, session, history)
    }

    private func hostRootTabView(
        client: APIClient,
        session: AuthSession,
        history: LessonHistoryStore,
        homeNavigation: HomeNavigationState,
        driver: RootTabTestDriver
    ) throws -> UIWindow {
        let rootView = RootTabView(
            service: StudyService(client: client),
            history: history,
            initialTab: .home,
            homeNavigation: homeNavigation,
            testDriver: driver
        )
        .environmentObject(session)

        let controller = UIHostingController(rootView: rootView)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return window
    }

    private func tearDown(window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// 导航等待超时错误：首个阶段失败即终止当前用例，避免后续多轮继续空转产生雪崩超时。
    private struct WaitTimeoutError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func waitUntil(
        _ window: UIWindow,
        stage: String,
        timeout: TimeInterval = 10,
        context: () -> String = { "" },
        matches: () -> Bool
    ) async throws {
        // 使用真实墙钟截止时间而非固定循环次数，既避免 Intel 模拟器过载时单轮超时被放大到几十秒，
        // 又能给冷启动首帧渲染留足裕量；条件满足后立即返回，不会额外拖慢测试。
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            window.layoutIfNeeded()
            if matches() { return }
            if Date() >= deadline { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw WaitTimeoutError(message: "首页快捷练习导航回归测试超时：\(stage) [\(context())]")
    }
}

/// 线程安全的综合本地桩服务，为真实 `RootTabView` 及其四入口子页返回符合后端 DTO 的 JSON。
private final class QuickEntryMockServer {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    private let queueData: Data
    private let dueData: Data
    private let lessonData: Data

    init() throws {
        self.queueData = try StudyMockServer.queue(["101", "102"])
        self.dueData = try StudyMockServer.queue(["201"])
        let lessonJSON: [String: Any] = [
            "id": "20",
            "courseId": "7",
            "title": "Coffee Shop Conversation",
            "version": 1,
            "sentences": [
                ["text": "Good morning, how can I help you?", "translation": "早上好，有什么可以帮您？"],
                ["text": "I would like a cup of coffee, please.", "translation": "请给我来一杯咖啡。"]
            ],
            "progress": [
                "contentVersion": 1,
                "sentenceIndex": 0,
                "positionMs": 0,
                "completed": false
            ]
        ]
        self.lessonData = try JSONSerialization.data(withJSONObject: lessonJSON)
    }

    func decodedLessonDetail() throws -> LessonDetail {
        try JSONDecoder().decode(LessonDetail.self, from: lessonData)
    }

    func requestCount(for path: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[path, default: 0]
    }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        let path = request.url?.path ?? ""
        lock.lock()
        counts[path, default: 0] += 1
        lock.unlock()

        switch path {
        case "/api/v1/study/queue":
            return MockHTTPResponse(chunks: [queueData])
        case "/api/v1/study/due":
            return MockHTTPResponse(chunks: [dueData])
        case "/api/v1/statistics/overview":
            return try statisticsJSON(statisticsOverviewJSON())
        case "/api/v1/courses":
            let json: [String: Any] = [
                "items": [
                    ["id": "7", "title": "测试课程", "description": "日常口语", "lessonCount": 2, "completedCount": 0]
                ],
                "nextAfterId": NSNull()
            ]
            return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
        case "/api/v1/courses/7/lessons":
            let json: [String: Any] = [
                "items": [
                    ["id": "20", "courseId": "7", "title": "Coffee Shop Conversation",
                     "currentVersion": 1, "updatedAt": "2026-12-08T00:00:00Z"]
                ],
                "nextAfterId": NSNull()
            ]
            return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
        case "/api/v1/lessons/20":
            return MockHTTPResponse(chunks: [lessonData])
        case "/api/v1/lessons/20/media":
            return MockHTTPResponse(statusCode: 204)
        case "/api/v1/lessons/20/grammar-points":
            return MockHTTPResponse(chunks: [Data("[]".utf8)])
        case "/api/v1/me/lessons/20/progress":
            return MockHTTPResponse(statusCode: 204)
        case "/api/v1/speaking-tasks":
            return try speakingTasksJSON([speakingTaskJSON()])
        case "/api/v1/me/speaking-task-completions":
            return try speakingTasksJSON([speakingCompletionJSON()])
        case "/api/v1/grammar-points":
            return try grammarJSON([grammarPointSummary()])
        case "/api/v1/me/grammar-summary":
            return try grammarJSON([grammarSummary()])
        case "/api/v1/ai/conversations":
            return try chatJSON([] as [[String: Any]])
        case "/api/v1/ai/conversations/capabilities":
            return try chatJSON(chatCapabilitiesFixture())
        case "/api/v1/tts/capabilities":
            return MockHTTPResponse(chunks: [Data(#"{"configured":false}"#.utf8)])
        default:
            return MockHTTPResponse(statusCode: 200, chunks: [Data("{}".utf8)])
        }
    }
}

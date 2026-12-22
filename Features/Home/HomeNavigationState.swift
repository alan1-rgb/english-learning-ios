import SwiftUI

/// 首页与练习中心点击 `HubRoute` 后的纯路由解析结果。
/// 把“决定推入哪个首页子页”还是“切去课文 Tab 选课”抽成值类型，
/// 既能让 `HomeView` 保持简洁，也能让单元测试直接复用同一份生产分发逻辑。
enum HomeRouteAction: Equatable {
    /// 在首页单一 `NavigationStack` 中推入指定子页面。
    /// 当 `resetsDictationDraft` 为 `true`（阅读或听力入口）时，只有确认本次确实会推入新页才清空听写草稿。
    case push(HomePage, resetsDictationDraft: Bool)
    /// 切换到「课文」Tab 并回到「我的课程」根页（例如本机没有阅读历史时点阅读/听力/听写，或直接点选择课文）。
    case showAllCourses
    /// 单词相关工具应由「单词中心」打开，不通过首页快捷路由处理。
    case unsupported
}

/// 首页与练习中心共享的纯路由解析器：
/// 根据当前点击的 `HubRoute`、本机最近一条阅读历史、已加载详情/课程列表与当前聊天会话 ID，
/// 确定性地决定下一步应该推入首页栈还是切换到「课文」Tab。
enum HomeRouteResolver {
    static func resolve(
        route: HubRoute,
        recentHistory: LessonHistoryEntry?,
        loadedDetail: LessonDetail? = nil,
        loadedCourseTitle: String? = nil,
        courses: [LessonCourse] = [],
        currentConversationID: String? = nil
    ) -> HomeRouteAction {
        switch route.destination {
        case .reader(let blind):
            // 本机还没有任何阅读历史时，不能强行打开空白阅读器，而是跳到「我的课程」供用户选课。
            guard let recent = recentHistory else { return .showAllCourses }
            let detail = loadedDetail?.id == recent.id ? loadedDetail : nil
            let course = detail?.courseId ?? recent.courseId
            let title = courses.first { $0.id == course }?.title ?? (detail == nil ? nil : loadedCourseTitle)
            let page = HomePage.reader(id: recent.id, course: course, title: title ?? "课程", blind: blind)
            return .push(page, resetsDictationDraft: true)
        case .dictation:
            guard let recent = recentHistory else { return .showAllCourses }
            return .push(.dictation(recent.id), resetsDictationDraft: false)
        case .lessons:
            return .showAllCourses
        case .history:
            return .push(.app(.learningHistory), resetsDictationDraft: false)
        case .speaking:
            return .push(.speaking, resetsDictationDraft: false)
        case .grammar:
            return .push(.grammar, resetsDictationDraft: false)
        case .matching:
            return .push(.matching, resetsDictationDraft: false)
        case .chat:
            return .push(.chat(currentConversationID), resetsDictationDraft: false)
        case .study, .wordbook, .notebook, .dictionary:
            return .unsupported
        }
    }
}

/// 首页导航栈的集中状态机：
/// 1. 维护绑定给 `HomeView` 单一永久 `NavigationStack(path:)` 的真实 `NavigationPath`；
/// 2. 维护强类型镜像栈 `pushedPages`，弥补 `NavigationPath` 无法读取栈顶元素的限制，用于防双击重复推入与单元测试断言；
/// 3. 维护纯逻辑代次 `navigationGeneration`（不再用 `.id(UUID)` 销毁重建 `NavigationStack`）：
///    每次 `resetToRoot()` 仅清空 `path` 并递增代次，从而既彻底避免创建新旧两个 `UIKitNavigationBar` 引发真机闪退，
///    又能精准拦截旧子页在出栈过渡期延迟触发的 `onAppear`，防止首页 `.home` 底栏高亮被意外覆写。
@MainActor
final class HomeNavigationState: ObservableObject {
    /// 绑定给 `HomeView` 内部唯一永久 `NavigationStack(path:)` 的真实导航路径。
    @Published var path = NavigationPath()
    /// 与 `path` 对应的强类型镜像栈（记录经由首页 `push(_:)` 推入的 `HomePage` 序列）。
    @Published private(set) var pushedPages: [HomePage] = []
    /// 首页 Tab 激活时，底部胶囊栏应该高亮哪一个图标（例如从首页进入“口语”时高亮“聊天”）。
    @Published var highlightedTab: AppTab = .home
    /// 纯逻辑导航代次：每次非空 `resetToRoot()` 递增 1。
    /// 它**绝不**作为 `.id(...)` 挂在 SwiftUI 视图上，仅用于区分当前代次与旧出栈过渡期的延迟 `onAppear` 回调。
    @Published private(set) var navigationGeneration: UInt64 = 0

    /// 重置重入保护标记：在 `resetToRoot()` 同步执行清空路径期间拦截并发 `push` 或 `syncPathCount` 回写。
    private var isResetting = false
    /// 脱敏路由面包屑记录回调（默认写入 `CrashLogStore.shared`，单元测试可注入替身断言）。
    private let recordBreadcrumb: (String) -> Void

    /// 当前是否允许接收新的推入操作：
    /// 由于不再通过 `.id(UUID)` 销毁重建 `NavigationStack`，不存在“等待新栈挂载”的悬空过渡态，
    /// 只需在 `resetToRoot()` 同步执行瞬间防重入即可，避免误锁用户的正常连续点击。
    var isReadyForNavigation: Bool {
        !isResetting
    }

    /// 初始化首页导航状态机。
    /// - Parameters:
    ///   - initialPages: 可选预推入页面列表（用于 `#if DEBUG` 截图模式或测试直接落到子页面）。
    ///   - initialHighlightedTab: 可选初始底栏高亮；未提供时自动根据 `initialPages.last?.tab` 或 `.home` 推导。
    ///   - recordBreadcrumb: 脱敏面包屑回调，默认接入 `CrashLogStore.shared.recordBreadcrumb`。
    init(
        initialPages: [HomePage] = [],
        initialHighlightedTab: AppTab? = nil,
        recordBreadcrumb: @escaping (String) -> Void = { CrashLogStore.shared.recordBreadcrumb($0) }
    ) {
        self.recordBreadcrumb = recordBreadcrumb
        var initialPath = NavigationPath()
        for page in initialPages {
            initialPath.append(page)
        }
        self.path = initialPath
        self.pushedPages = initialPages
        self.highlightedTab = initialPages.last?.tab ?? initialHighlightedTab ?? .home
    }

    /// 响应 `HomeView` 根页的 `.onAppear` 生命周期回调：
    /// 1. 校验回调携带的逻辑代次必须与当前 `navigationGeneration` 一致且未处于重置期；
    /// 2. 仅当导航栈确实停留在首页根页（路径与镜像栈均为空）时，才幂等将底栏高亮同步回 `.home`，
    ///    避免预推入子页或栈非空时误把子页对应的底栏高亮冲掉。
    func handleRootAppear(for generation: UInt64) {
        guard !isResetting, generation == navigationGeneration else { return }
        if path.isEmpty && pushedPages.isEmpty {
            updateHighlightedTabIfNeeded(.home)
        }
    }

    /// 响应 `HomeView` 中 `HomePage` 目的页的 `.onAppear` 生命周期回调：
    /// 仅当该目的页属于当前逻辑代次、未处于重置期、路径非空且仍位于强类型镜像栈顶时，
    /// 才同步对应底栏高亮；若用户已点底栏“首页”触发 `resetToRoot()`，出栈过渡中的旧子页即便延迟触发 `onAppear`，
    /// 也会因代次过期或栈已清空被拦截，不会覆写首页 `.home` 高亮。
    func handleDestinationAppear(_ page: HomePage, for generation: UInt64) {
        guard !isResetting,
              generation == navigationGeneration,
              !path.isEmpty,
              pushedPages.last == page else {
            return
        }
        updateHighlightedTabIfNeeded(page.tab)
    }

    /// 响应 `HomeView` 中二级 `AppRoute` 目的页（例如学习历史内部通过 `NavigationLink(value: AppRoute)` 推入的生词本/统计页）的 `.onAppear`：
    /// 这类页面不经过 `pushedPages`，因此用“未处于重置期 + 属于当前逻辑代次 + 导航路径非空”作为守卫，
    /// 防止旧代次出栈过渡中的二级页面延迟触发 `onAppear` 污染首页 `.home` 底栏高亮。
    func handleAppRouteAppear(_ route: AppRoute, for generation: UInt64) {
        guard !isResetting,
              generation == navigationGeneration,
              !path.isEmpty else {
            return
        }
        updateHighlightedTabIfNeeded(HomePage.app(route).tab)
    }

    /// 响应 `HomeView` 中经由课程目录推入的二级 `LessonsRoute` 页面（例如首页点某门课程再点具体课文）的 `.onAppear`：
    /// 与 `AppRoute` 一致，用逻辑代次与非空路径守卫，确保底栏高亮归属 `.lessons` 且不会被过期回调污染。
    func handleLessonsRouteAppear(for generation: UInt64) {
        guard !isResetting,
              generation == navigationGeneration,
              !path.isEmpty else {
            return
        }
        updateHighlightedTabIfNeeded(.lessons)
    }

    /// 将课文阅读页的值类型二级路由（听写 / 设置 / 查词详情）推入首页唯一 `NavigationStack(path:)`：
    /// 受重置期防重入保护，同时记录脱敏面包屑并更新底栏高亮。
    @discardableResult
    func pushLessonReaderDestination(_ destination: LessonReaderDestination) -> Bool {
        guard isReadyForNavigation else { return false }
        path.append(destination)
        updateHighlightedTabIfNeeded(destination.tab)
        recordBreadcrumb("push:\(destination.breadcrumbName)")
        return true
    }

    /// 响应 `HomeView` 中 `LessonReaderDestination` 目的页的 `.onAppear`：
    /// 用逻辑代次与非空路径守卫，避免已出栈的旧听写/设置/查词页延迟覆写底栏高亮。
    func handleLessonReaderDestinationAppear(_ destination: LessonReaderDestination, for generation: UInt64) {
        guard !isResetting,
              generation == navigationGeneration,
              !path.isEmpty else {
            return
        }
        updateHighlightedTabIfNeeded(destination.tab)
    }

    /// 判断当前是否允许推入指定页面（未处于重置期，且与当前栈顶不重复）。
    func canPush(_ page: HomePage) -> Bool {
        guard isReadyForNavigation else { return false }
        if pushedPages.last == page && !path.isEmpty {
            return false
        }
        return true
    }

    /// 推入一个首页二级/三级页面，带栈顶去重和重置期防重入保护。
    /// - Returns: 实际发生了推入返回 `true`；被去重或防重入拦截返回 `false`。
    @discardableResult
    func push(_ page: HomePage) -> Bool {
        guard canPush(page) else { return false }
        pushedPages.append(page)
        path.append(page)
        updateHighlightedTabIfNeeded(page.tab)
        recordBreadcrumb("push:\(page.breadcrumbName)")
        return true
    }

    /// 安全、幂等地将首页导航栈重置回根页：
    /// - 若已在首页根页且高亮为 `.home`，直接幂等返回，不递增逻辑代次也不写入多余面包屑；
    /// - 否则在禁用隐式动画的 `Transaction` 中清空 `path` 与镜像栈、复位高亮为 `.home` 并递增 `navigationGeneration`，
    ///   **绝不重建 `NavigationStack`**，从根源消除新旧两个 `UIKitNavigationBar` 并存的可能。
    func resetToRoot() {
        guard !path.isEmpty || !pushedPages.isEmpty || highlightedTab != .home else {
            return
        }

        isResetting = true
        defer { isResetting = false }

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            pushedPages.removeAll()
            if !path.isEmpty {
                path.removeLast(path.count)
            }
            highlightedTab = .home
            navigationGeneration &+= 1
        }
        recordBreadcrumb("reset:home")
    }

    /// 当用户通过系统边缘右滑手势或左上角返回按钮 pop 页面时，由 `.onChange(of: navigation.path.count)` 调用。
    /// 负责把强类型镜像栈 `pushedPages` 裁剪到与底层 `path.count` 一致，并在退回根页时恢复底栏高亮。
    func syncPathCount(_ count: Int) {
        guard !isResetting else { return }
        let safeCount = max(0, count)
        if safeCount < pushedPages.count {
            pushedPages.removeLast(pushedPages.count - safeCount)
        }
        if safeCount == 0 {
            updateHighlightedTabIfNeeded(.home)
        } else if pushedPages.count == safeCount, let top = pushedPages.last {
            updateHighlightedTabIfNeeded(top.tab)
        }
    }

    /// 幂等更新底栏高亮，避免在 `onAppear` 中重复赋值触发不必要的跨视图树刷新循环。
    func updateHighlightedTabIfNeeded(_ tab: AppTab) {
        guard highlightedTab != tab else { return }
        highlightedTab = tab
    }
}

extension HomePage {
    /// 纯静态脱敏路由名称，仅供崩溃日志面包屑记录，绝不包含任何 ID、标题或用户输入。
    var breadcrumbName: String {
        switch self {
        case .practice: return "practice"
        case .app(let route): return "app.\(route.rawValue)"
        case .catalog: return "catalog"
        case .speaking: return "speaking"
        case .grammar: return "grammar"
        case .matching: return "matching"
        case .chat: return "chat"
        case .reader(_, _, _, let blind): return blind ? "listening" : "reader"
        case .dictation: return "dictation"
        }
    }
}

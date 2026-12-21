import SwiftUI

/// 首页导航栈的集中状态机：
/// 1. 保留 `NavigationPath` 以完全兼容 `LearningHistoryView` 内部使用 `NavigationLink(value: AppRoute)` 的二级导航；
/// 2. 额外维护强类型镜像栈 `pushedPages`，弥补 `NavigationPath` 黑盒无法查看栈顶的问题，用于防双击重复推入与单元测试断言；
/// 3. 维护独立的 `stackID`，仅挂在 `HomeView` 内部的 `NavigationStack` 上，确保重置回首页根页时彻底重建底层 `UINavigationController`
///    以根除导航栏隐藏/显示状态撕裂，同时**不销毁** `HomeView` 持有的 `@StateObject`（课程列表、预览模型、听写草稿）。
@MainActor
final class HomeNavigationState: ObservableObject {
    /// 绑定给 `HomeView` 内部 `NavigationStack(path:)` 的真实导航路径。
    @Published var path = NavigationPath()
    /// 与 `path` 对应的强类型镜像栈（记录通过首页 `push(_:)` 推入的 `HomePage` 序列）。
    @Published private(set) var pushedPages: [HomePage] = []
    /// 首页 Tab 激活时，底部胶囊栏应该高亮哪一个图标（例如从首页进入“口语”时高亮“聊天”）。
    @Published var highlightedTab: AppTab = .home
    /// 仅作用于 `HomeView` 内部 `NavigationStack` 的身份标识；变化时会重建全新导航控制器，消除旧栈残留状态。
    @Published private(set) var stackID = UUID()
    /// 最近一次在真实 SwiftUI 视图树中完成挂载（根页触发 `onAppear`）的 `stackID`。
    /// 尚未挂载到界面（如纯单元测试）时为 `nil`；挂载后若与当前 `stackID` 不一致，说明新栈仍在重建过渡中，需拦截重入 `push`。
    @Published private(set) var mountedStackID: UUID?

    /// 重置重入保护标记：在 `resetToRoot()` 同步执行期间拦截并发 `push` 或 `syncPathCount` 回写。
    private var isResetting = false
    /// 脱敏路由面包屑记录回调（默认写入 `CrashLogStore.shared`，单元测试可注入替身断言）。
    private let recordBreadcrumb: (String) -> Void

    /// 当前导航栈是否已就绪接收新的推入操作：
    /// - 未挂载视图时（`mountedStackID == nil`，例如纯逻辑单测）默认放行；
    /// - 挂载到真实界面后，必须等重建出的新 `NavigationStack` 触发根页 `onAppear` 后才放行，
    ///   防止重置栈与二次 `push` 合并到同一帧造成 SwiftUI 导航绑定失效或重入冲突。
    var isReadyForNavigation: Bool {
        guard !isResetting else { return false }
        if let mountedStackID {
            return mountedStackID == stackID
        }
        return true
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

    /// 由 `HomeView` 根页 `.onAppear` 调用，标记对应 `stackID` 的底层 `NavigationStack` 已完成挂载并可安全推入子页。
    /// 只接受与当前活跃 `stackID` 一致的挂载上报，避免被替换的旧栈在卸载过渡期延迟触发 `onAppear` 时误将新栈提前标为就绪。
    func markStackMounted(_ id: UUID) {
        guard id == stackID, mountedStackID != id else { return }
        mountedStackID = id
    }

    /// 响应 `HomeView` 根页的 `.onAppear` 生命周期回调：
    /// 1. 校验回调所属的 `stackID` 必须仍是当前活跃导航栈且未处于重置过渡期，过滤旧栈残余回调；
    /// 2. 登记当前导航栈已完成挂载，放行后续快捷练习推入；
    /// 3. 仅当导航栈确实停留在首页根页（路径与镜像栈均为空）时，才幂等将底栏高亮同步回 `.home`，
    ///    避免预推入子页或栈非空时误把子页对应的底栏高亮冲掉。
    func handleRootAppear(for stackID: UUID) {
        guard !isResetting, stackID == self.stackID else { return }
        markStackMounted(stackID)
        if path.isEmpty && pushedPages.isEmpty {
            updateHighlightedTabIfNeeded(.home)
        }
    }

    /// 响应 `HomeView` 中 `HomePage` 目的页的 `.onAppear` 生命周期回调：
    /// 仅当该目的页属于当前活跃 `NavigationStack`、未处于重置期、路径非空且仍位于强类型镜像栈顶时，
    /// 才同步对应底栏高亮；如果用户已点击底栏“首页”触发 `resetToRoot()`，旧栈里正在卸载或过渡中的
    /// 口语/阅读/听力页面即便延迟触发 `onAppear`，也会被此处拦截，不会再把首页 `.home` 高亮覆写回 `.chat` 或 `.lessons`。
    func handleDestinationAppear(_ page: HomePage, for stackID: UUID) {
        guard !isResetting,
              stackID == self.stackID,
              !path.isEmpty,
              pushedPages.last == page else {
            return
        }
        updateHighlightedTabIfNeeded(page.tab)
    }

    /// 响应 `HomeView` 中二级 `AppRoute` 目的页（例如学习历史内部通过 `NavigationLink(value: AppRoute)` 推入的生词本/统计页）的 `.onAppear`：
    /// 这类页面不经过 `pushedPages`，因此用“未处于重置期 + 属于当前活跃 `stackID` + 导航路径非空”作为守卫，
    /// 防止废弃旧栈里的二级页面延迟触发 `onAppear` 污染首页 `.home` 底栏高亮。
    func handleAppRouteAppear(_ route: AppRoute, for stackID: UUID) {
        guard !isResetting,
              stackID == self.stackID,
              !path.isEmpty else {
            return
        }
        updateHighlightedTabIfNeeded(HomePage.app(route).tab)
    }

    /// 判断当前是否允许推入指定页面（栈已就绪、未处于重置过渡期，且与栈顶不重复）。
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

    /// 安全重置首页导航栈回到首页根页：
    /// - 若已在首页根页且高亮为 `.home`，直接幂等返回，**不替换 `path` 也不更换 `stackID`**，避免无意义重建；
    /// - 否则在禁用隐式动画的 `Transaction` 中清空路径并更换 `stackID`，彻底销毁旧 `UINavigationController`，
    ///   避免旧栈的 pop 过渡与 `UITabBarController` 切页或导航栏隐藏/显示切换发生竞争而闪退。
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
            stackID = UUID()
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

import Combine
import SwiftUI

/// 全站 5 个主 Tab 的集中导航状态机：
/// 核心架构不变量：
/// 1. 整个登录会话周期内，5 个 Tab 各自仅有一个永久稳定的 `NavigationStack(path:)`，
///    **绝不**通过 `.id(UUID)` 销毁或重建任意一个 Tab 的导航栈，彻底根除 iOS 18 真机上
///    新旧两个 `UIKitNavigationBar` 争夺同一个 `topItem` 导致的 `NSInternalInconsistencyException` 闪退；
/// 2. 切换 Tab、点击首页「查看全部」或无阅读历史点击「听力/阅读」需要回到目标 Tab 根页时，
///    仅以状态驱动方式对对应 `NavigationPath` 与局部搜索/弹层状态执行幂等清理；
/// 3. 将状态变更逻辑与视图解耦，支持在 XCTest 中进行 100% 确定性的无网络状态机矩阵回归测试。
@MainActor
final class RootTabNavigationState: ObservableObject {
    /// 当前选中的底部主 Tab。
    @Published var selection: AppTab
    /// 首页 Tab 专属导航状态机（持有首页单一永久 `NavigationStack` 的 `path`、镜像栈、底栏高亮与逻辑代次）。
    let homeNavigation: HomeNavigationState
    /// 「课文」Tab 单一永久 `NavigationStack` 的导航路径；清空即可退回「我的课程」根页。
    @Published var lessonsPath = NavigationPath()
    /// 「我的」Tab 单一永久 `NavigationStack` 的导航路径；清空即可退回「我的」根页。
    @Published var mePath = NavigationPath()
    /// 通知 `LessonsView` 收起搜索栏并清空关键词的递增信号（不触发视图重建）。
    @Published private(set) var lessonsResetVersion = 0
    /// 通知 `MeView` 收起底部说明弹层的递增信号（不触发视图重建）。
    @Published private(set) var meResetVersion = 0
    /// 通知 `StudyView` 幂等清空二级工具路径并收起弹层的递增信号（不触发视图重建）。
    @Published private(set) var studyResetVersion = 0
    /// 通知 `ChatView` 幂等清空对话/口语任务路径并收起新建弹层的递增信号（不触发视图重建）。
    @Published private(set) var chatResetVersion = 0

    /// 记录 `LessonsView` 当前是否处于展开搜索框或有搜索词状态，用于判断回到根页时是否需要发送收起信号。
    private(set) var isLessonsSearchActive = false
    /// 记录 `MeView` 当前是否展示了「离线内容 / 导入提示」底部弹层，用于判断回到根页时是否需要发送收起信号。
    private(set) var isMeNoticePresented = false

    /// 脱敏面包屑回调，默认写入 `CrashLogStore.shared`，单元测试可注入数组收集断言。
    private let recordBreadcrumb: (String) -> Void
    /// 将子状态机 `homeNavigation` 的变更转发给订阅本对象的 `RootTabView`，确保底栏高亮实时刷新。
    private var homeChangeCancellable: AnyCancellable?

    /// 底部胶囊栏实际应该高亮的 Tab：
    /// 停留在 `.home` 时，若首页栈内推入了二级页（如口语、阅读器），则高亮该二级页归属的 Tab；否则高亮当前选中 Tab。
    var effectiveHighlightedTab: AppTab {
        selection == .home ? homeNavigation.highlightedTab : selection
    }

    init(
        initialTab: AppTab = .home,
        homeNavigation: HomeNavigationState? = nil,
        recordBreadcrumb: @escaping (String) -> Void = { CrashLogStore.shared.recordBreadcrumb($0) }
    ) {
        self.selection = initialTab
        let resolvedHome = homeNavigation ?? HomeNavigationState(
            initialHighlightedTab: initialTab,
            recordBreadcrumb: recordBreadcrumb
        )
        self.homeNavigation = resolvedHome
        self.recordBreadcrumb = recordBreadcrumb
        // 使用 weak self 防止循环引用；当首页内部 highlightedTab 变更时通知 RootTabView 重绘底栏胶囊。
        self.homeChangeCancellable = resolvedHome.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    /// 由 `LessonsView` 同步其搜索展开/输入态，使 `resetLessonsIfNeeded()` 在干净根页上严格幂等。
    func setLessonsSearchActive(_ active: Bool) {
        isLessonsSearchActive = active
    }

    /// 由 `MeView` 同步其底部说明弹层展示态，使 `resetMeIfNeeded()` 在干净根页上严格幂等。
    func setMeNoticePresented(_ presented: Bool) {
        isMeNoticePresented = presented
    }

    /// 点击底部胶囊栏切换主 Tab（包括重新点击当前已选中项以回到根页）：
    /// 1. 记录脱敏面包屑；
    /// 2. 幂等重置首页栈（不重建 NavigationStack）；
    /// 3. 幂等清空目标 Tab 的二级导航栈或局部弹层；
    /// 4. 在无动画事务中切换 `selection`，防止底部胶囊平移隐式动画泄漏进 `UITabBarController` 过渡帧。
    func selectTab(_ tab: AppTab) {
        recordBreadcrumb("tab:\(tab.rawValue)")
        homeNavigation.resetToRoot()
        resetTabToRoot(tab)
        updateSelection(tab)
    }

    /// 首页「查看全部」、历史空态或无本机阅读历史点击「阅读/听力/听写」的统一动作：
    /// 切到 `.lessons` 并确保「我的课程」回到根页且退出搜索态，绝不重建 `LessonsView` 的 `NavigationStack`。
    func showAllCourses() {
        recordBreadcrumb("tab:lessons.allCourses")
        homeNavigation.resetToRoot()
        resetLessonsIfNeeded()
        updateSelection(.lessons)
    }

    /// 首页点击「开始今日学习」卡片的统一动作：
    /// 先调用调用方传入的业务准备闭包（例如 `study.startToday()`），再重置首页与学习栈并切到 `.study`。
    func startTodayStudy(prepare: () -> Void = {}) {
        prepare()
        recordBreadcrumb("tab:study.today")
        homeNavigation.resetToRoot()
        resetStudy()
        updateSelection(.study)
    }

    /// 执行由 `HomeRouteResolver` 解析出的首页快捷入口动作（供生产代码与确定性矩阵单测共用）。
    @discardableResult
    func performHomeRouteAction(
        _ action: HomeRouteAction,
        beforeReaderPush: (() -> Void)? = nil
    ) -> Bool {
        switch action {
        case .push(let page, let resetsDictationDraft):
            guard homeNavigation.canPush(page) else { return false }
            if resetsDictationDraft {
                beforeReaderPush?()
            }
            return homeNavigation.push(page)
        case .showAllCourses:
            showAllCourses()
            return true
        case .unsupported:
            assertionFailure("单词工具应由单词中心打开")
            return false
        }
    }

    /// 按目标 Tab 分发对应的根页重置动作。
    private func resetTabToRoot(_ tab: AppTab) {
        switch tab {
        case .home:
            // 首页栈已在调用前通过 `homeNavigation.resetToRoot()` 幂等清理，此处无需重复操作。
            break
        case .lessons:
            resetLessonsIfNeeded()
        case .me:
            resetMeIfNeeded()
        case .study:
            resetStudy()
        case .chat:
            resetChat()
        }
    }

    /// 幂等重置「课文」Tab 回到「我的课程」根页：
    /// 仅当路径非空或搜索栏处于展开/输入态时才清空 `lessonsPath` 并递增 `lessonsResetVersion`；
    /// 已在干净根页时严格 no-op，不触发任何多余视图刷新。
    private func resetLessonsIfNeeded() {
        guard !lessonsPath.isEmpty || isLessonsSearchActive else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if !lessonsPath.isEmpty {
                lessonsPath.removeLast(lessonsPath.count)
            }
            isLessonsSearchActive = false
            lessonsResetVersion += 1
        }
    }

    /// 幂等重置「我的」Tab 回到「我的」根页：
    /// 仅当路径非空或底部说明弹层打开时才清空 `mePath` 并递增 `meResetVersion`；已在干净根页时严格 no-op。
    private func resetMeIfNeeded() {
        guard !mePath.isEmpty || isMeNoticePresented else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if !mePath.isEmpty {
                mePath.removeLast(mePath.count)
            }
            isMeNoticePresented = false
            meResetVersion += 1
        }
    }

    /// 通知「单词」Tab 清空工具二级路径并关闭局部弹层；`StudyView` 内部在已在干净根页时会直接跳过清空。
    private func resetStudy() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            studyResetVersion += 1
        }
    }

    /// 通知「聊天」Tab 清空会话/口语任务路径并关闭新建弹层；`ChatView` 内部在已在干净根页时会直接跳过清空。
    private func resetChat() {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            chatResetVersion += 1
        }
    }

    /// 在无动画事务中更新当前选中 Tab：
    /// 底部 `CapsuleTabBar` 自身的胶囊平移仍由其内部的 `.animation(..., value: selection)` 独立驱动，
    /// 而外层 `UITabBarController` 的 Tab 切换不会夹带动画事务，避免导航栏布局竞争。
    private func updateSelection(_ tab: AppTab) {
        guard selection != tab else { return }
        withTransaction(Transaction(animation: nil)) {
            selection = tab
        }
    }
}

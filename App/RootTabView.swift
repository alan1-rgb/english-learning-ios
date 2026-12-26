import SwiftUI

/// TabView 负责页面与选中状态，底部的自定义视图只负责绘制和切换 Tab。
@MainActor
struct RootTabView: View {
    // 全站 5 个 Tab 的导航状态由集中状态机统一管理：
    // 每个 Tab 在整个登录会话内始终保持单一永久稳定的 NavigationStack(path:)，
    // 彻底移除旧版 `.id(xxxNavigationID)` 销毁重建逻辑，从根源消除真机双 UIKitNavigationBar 闪退。
    @StateObject private var rootNavigation: RootTabNavigationState
    // 录音覆盖层属于所有 Tab 的共同祖先，绘制时不会改变下方输入按钮的尺寸和触摸归属。
    @State private var recordingPresentation: ChatRecordingOverlaySource?
    /// 录音按钮上报的全局坐标锚点，供根层浮层精准对齐光晕与锁头胶囊。
    @State private var recordingAnchorFrame: CGRect = .zero
    /// 登录会话级全局撤销吐司状态机：由根容器统一持有并经 Environment 注入全部 5 个 Tab，
    /// 退后台或登出销毁前自动结算未到期提交，保证删除操作不丢失、不误延。
    @StateObject private var undoToast = AppUndoToastStore()
    /// 子页面上报的额外底部避让高度（例如聊天详情页避让输入栏），防止 Toast 遮挡底部控件。
    @State private var undoToastBottomInset: CGFloat = 0
    @StateObject private var today: TodayModel
    @StateObject private var study: StudyModel
    @ObservedObject private var history: LessonHistoryStore
    /// 账号级离线缓存仓库：从 AuthSession 透传到学习模型、课文服务与「我的 → 离线内容」。
    private let offlineCache: OfflineCacheStore
    /// O3 账号级待同步闪卡评分队列：与 `offlineCache` 共享账号隔离目录。
    private let offlineReviewQueue: OfflineReviewQueueStore
    /// O3 当前登录会话专属的幂等补传协调器：监听网络恢复与前台切换，登出或切号时随根容器销毁停止。
    @StateObject private var offlineReviewSync: OfflineReviewSyncCoordinator
    @Environment(\.scenePhase) private var scenePhase
    // 课程和学习共用同一个 APIClient；LessonsService 将延迟保存绑定到本次登录。
    @State private var lessonsService: LessonsService
    // 聊天服务同样属于本次登录；旧页面不能在换账号后借用新凭据读取历史。
    @StateObject private var chat: ChatListModel
    // 首页和“我的”共享本次登录的客户端；路由延迟创建服务时，也不能借用新账号凭据。
    @State private var navigationClient: APIClient
    #if DEBUG
    /// 仅供 XCTest 端到端导航回归测试挂载的控制器引用，用于驱动真实的 `selectTab`、`showAllCourses` 与 `startTodayStudy`。
    private let testDriver: RootTabTestDriver?
    #endif

    /// 根 Tab 持有本次登录的业务模型；退出登录后整棵视图移除，下一次登录创建全新队列。
    /// `homeNavigation` 与 `rootNavigation` 默认内部创建，允许单元测试传入外部观测实例进行导航状态断言。
    init(
        service: StudyService,
        history: LessonHistoryStore? = nil,
        offlineCache: OfflineCacheStore? = nil,
        offlineReviewQueue: OfflineReviewQueueStore? = nil,
        networkMonitor: (any NetworkReachabilityProviding)? = nil,
        homeNavigation: HomeNavigationState? = nil,
        rootNavigation: RootTabNavigationState? = nil
    ) {
        // 生产环境由 AuthSession 注入；空历史与空离线仓库仅供未登录预览使用。
        let history = history ?? LessonHistoryStore()
        let resolvedOfflineCache = offlineCache ?? OfflineCacheStore()
        let resolvedReviewQueue = offlineReviewQueue ?? OfflineReviewQueueStore(offlineCache: resolvedOfflineCache)
        let todayModel = TodayModel(service: service)
        let syncCoordinator = OfflineReviewSyncCoordinator(
            service: service,
            queueStore: resolvedReviewQueue,
            snapshotStore: StudyOfflineSnapshotStore(cacheStore: resolvedOfflineCache),
            networkMonitor: networkMonitor ?? SystemNetworkMonitor(),
            onSyncConverged: { [weak todayModel] _ in
                Task { await todayModel?.refresh() }
            }
        )
        self.history = history
        self.offlineCache = resolvedOfflineCache
        self.offlineReviewQueue = resolvedReviewQueue
        _offlineReviewSync = StateObject(wrappedValue: syncCoordinator)
        _rootNavigation = StateObject(
            wrappedValue: rootNavigation ?? RootTabNavigationState(
                initialTab: .home,
                homeNavigation: homeNavigation
            )
        )
        _today = StateObject(wrappedValue: todayModel)
        _study = StateObject(wrappedValue: StudyModel(
            service: service,
            offlineCache: resolvedOfflineCache,
            reviewQueue: resolvedReviewQueue,
            syncCoordinator: syncCoordinator
        ))
        // 将当前账号的 OfflineCacheStore 注入 LessonsService，打通 O2 课文正文与音频写穿及断网读听。
        _lessonsService = State(initialValue: LessonsService(
            client: service.client,
            history: history,
            offlineCache: resolvedOfflineCache
        ))
        _chat = StateObject(wrappedValue: ChatListModel(service: ChatService(client: service.client)))
        _navigationClient = State(initialValue: service.client.scopedToCurrentSession())
        #if DEBUG
        self.testDriver = nil
        #endif
    }

    #if DEBUG
    /// 调试截图与自动化测试专用构造器：允许指定初始 Tab、首页预推入页面、学习模式及测试驱动桥接。
    /// 仅存在于 DEBUG 构建中，Release 编译期完全剔除。
    init(
        service: StudyService,
        history: LessonHistoryStore? = nil,
        offlineCache: OfflineCacheStore? = nil,
        offlineReviewQueue: OfflineReviewQueueStore? = nil,
        networkMonitor: (any NetworkReachabilityProviding)? = nil,
        initialTab: AppTab,
        initialHomePages: [HomePage] = [],
        initialStudyMode: StudyModel.Mode = .flashcard,
        autoFlipFirstStudyCard: Bool = false,
        homeNavigation: HomeNavigationState? = nil,
        rootNavigation: RootTabNavigationState? = nil,
        testDriver: RootTabTestDriver? = nil
    ) {
        let history = history ?? LessonHistoryStore()
        let resolvedOfflineCache = offlineCache ?? OfflineCacheStore()
        let resolvedReviewQueue = offlineReviewQueue ?? OfflineReviewQueueStore(offlineCache: resolvedOfflineCache)
        let todayModel = TodayModel(service: service)
        let syncCoordinator = OfflineReviewSyncCoordinator(
            service: service,
            queueStore: resolvedReviewQueue,
            snapshotStore: StudyOfflineSnapshotStore(cacheStore: resolvedOfflineCache),
            networkMonitor: networkMonitor ?? ManualNetworkMonitor(isOnline: true),
            onSyncConverged: { [weak todayModel] _ in
                Task { await todayModel?.refresh() }
            }
        )
        self.history = history
        self.offlineCache = resolvedOfflineCache
        self.offlineReviewQueue = resolvedReviewQueue
        _offlineReviewSync = StateObject(wrappedValue: syncCoordinator)
        _rootNavigation = StateObject(
            wrappedValue: rootNavigation ?? RootTabNavigationState(
                initialTab: initialTab,
                homeNavigation: homeNavigation ?? HomeNavigationState(
                    initialPages: initialHomePages,
                    initialHighlightedTab: initialHomePages.last?.tab ?? initialTab
                )
            )
        )
        _today = StateObject(wrappedValue: todayModel)
        let studyModel = StudyModel(
            service: service,
            offlineCache: resolvedOfflineCache,
            reviewQueue: resolvedReviewQueue,
            syncCoordinator: syncCoordinator
        )
        studyModel.configureDebugSeed(mode: initialStudyMode, autoFlipFirstCard: autoFlipFirstStudyCard)
        _study = StateObject(wrappedValue: studyModel)
        _lessonsService = State(initialValue: LessonsService(
            client: service.client,
            history: history,
            offlineCache: resolvedOfflineCache
        ))
        _chat = StateObject(wrappedValue: ChatListModel(service: ChatService(client: service.client)))
        _navigationClient = State(initialValue: service.client.scopedToCurrentSession())
        self.testDriver = testDriver
    }
    #endif

    var body: some View {
        RootTabLayout {
            // 使用显式 5 个静态分支替代动态 ForEach，且任何分支都不挂 `.id(UUID)`：
            // 让 UITabBarController 底层 5 个子控制器及其内部的 UINavigationController / UINavigationBar
            // 在整个登录会话内身份完全固定，杜绝切页时两个导航栏争夺 topItem 的真机闪退。
            TabView(selection: $rootNavigation.selection) {
                tabContent(.home)
                tabContent(.study)
                tabContent(.chat)
                tabContent(.lessons)
                tabContent(.me)
            }
            // 根容器也明确隐藏系统栏，避免导航栈首次挂载或键盘改变安全区时恢复系统栏占位。
            // 子页面上的声明继续保留，确保切换 Tab 后同样生效。
            .toolbar(.hidden, for: .tabBar)
            // iOS 26+ 双守卫启用系统原生底部滚动渐隐，低版本与“降低透明度”下安全退化。
            .appBottomScrollEdgeEffect(for: .bottom)
            // 将 AppUndoToastHost 挂在 RootTabLayout 内容区之上（位于最外层 ChatRecordingOverlay 之下），
            // 通过 RootTabUndoToastOverlay 自动叠加当前有效底栏高度与子页避让高度（如聊天输入栏），
            // 键盘弹出或阅读页隐藏底栏时底栏高度自动归零，确保吐司始终贴合可用区底部且不遮挡底栏。
            .overlay(alignment: .bottom) {
                RootTabUndoToastOverlay(store: undoToast, extraBottomInset: undoToastBottomInset)
            }
        } bar: {
            // 全站五个 Tab 共用统一悬浮液态玻璃胶囊外壳 RootTabBarDock（62pt 胶囊 + 3pt 顶距 + 8pt 下移避让 = 73pt），
            // 消除多处硬编码漂移，并自带底部 EdgeEffect 渐隐与降低透明度纯色降级。
            RootTabBarDock(
                selection: Binding(
                    get: { rootNavigation.effectiveHighlightedTab },
                    set: selectTab
                )
            )
        }
        .environment(\.appUndoToast, undoToast)
        .onPreferenceChange(AppUndoToastBottomInsetKey.self) { undoToastBottomInset = $0 }
        .onPreferenceChange(ChatRecordingOverlaySourceKey.self) { recordingPresentation = $0 }
        .onPreferenceChange(ChatRecordingAnchorFrameKey.self) { recordingAnchorFrame = $0 }
        .task {
            // 会话建立/冷启动恢复后检查当前账号是否存在待同步离线评分，若在线则自动按 FIFO 补传。
            await offlineReviewSync.handleSessionActivated()
        }
        .onChange(of: scenePhase) { phase in
            // App 回到前台时仅在确有待同步评分且在线时触发补传，零后台轮询定时器。
            if phase == .active {
                offlineReviewSync.handleAppDidBecomeActive()
            } else if phase == .background {
                // App 退后台前立即结算未到期的可撤销提交，防止系统挂起后延迟删除被遗忘。
                undoToast.flushPendingCommits()
            }
        }
        .onDisappear {
            undoToast.flushPendingCommits()
            offlineReviewSync.stop()
        }
        .overlay {
            if let presentation = recordingPresentation {
                ChatRecordingOverlay(model: presentation.model, anchorFrame: recordingAnchorFrame)
                    .ignoresSafeArea()
            }
        }
        #if DEBUG
        .onAppear {
            testDriver?.bind(
                selectTab: { selectTab($0) },
                showAllCourses: { showAllCourses() },
                startTodayStudy: { startTodayStudy() },
                currentTab: { rootNavigation.selection },
                homeNavigation: { rootNavigation.homeNavigation },
                rootNavigation: { rootNavigation }
            )
        }
        #endif
    }

    /// 首页与学习 Tab 共用同一份聚合页依赖，确保单词中心、今日学习摘要、学习历史和正在进行的闪卡队列始终同步。
    /// 这里传入 chat.service（由本次登录持有的 ChatListModel 提供），避免换账号后串用旧凭据；
    /// 跨 Tab 跳转回调统一走 selectTab，顺带以状态驱动方式幂等清空目标导航栈与首页二级路径。
    private var hubDependencies: LearningHubDependencies {
        LearningHubDependencies(
            client: navigationClient,
            today: today,
            study: study,
            lessons: lessonsService,
            history: history,
            chat: chat.service,
            dictionary: lessonsService.dictionaryService,
            showAllCourses: showAllCourses,
            showChatHistory: { selectTab(.chat) },
            showStudy: { selectTab(.study) },
            offlineCache: offlineCache,
            offlineReviewQueue: offlineReviewQueue,
            offlineReviewSync: offlineReviewSync
        )
    }

    /// 为静态 5 分支 `TabView` 统一包装 `.tag`、`.tabItem` 与隐藏系统 TabBar 声明。
    private func tabContent(_ tab: AppTab) -> some View {
        page(for: tab)
            .tag(tab)
            .tabItem {
                Label(tab.title, systemImage: tab.symbol(isSelected: rootNavigation.selection == tab))
            }
            // iOS 16 支持隐藏系统 TabBar；每个子页面都声明，切页时不会恢复系统栏。
            .toolbar(.hidden, for: .tabBar)
    }

    @ViewBuilder
    private func page(for tab: AppTab) -> some View {
        switch tab {
        case .home:
            // 保留 P1 首页完整路由：首页与练习中心在 homeNavigation 单一永久栈中推入二级页面，并联动底栏高亮。
            HomeView(model: today, service: lessonsService, history: history, study: study, chat: chat,
                     navigationClient: navigationClient, navigation: rootNavigation.homeNavigation,
                     showAllCourses: showAllCourses, showChatHistory: { selectTab(.chat) },
                     startStudy: startTodayStudy, offlineCache: offlineCache)
        case .study:
            // 学习 Tab 注入共享聚合依赖与重置信号：点底栏“单词”或首页“开始今日学习”时只清空工具路径与弹层，不重建导航栈。
            StudyView(
                model: study,
                hubs: hubDependencies,
                resetSignal: rootNavigation.studyResetVersion
            )
        case .lessons:
            // 注入受控 navigationPath 与重置信号：切入「我的课程」或「查看全部」时仅清空路径与收起搜索栏，
            // 保持单一永久 NavigationStack 实例与已加载课程缓存，根除双导航栏闪退。
            LessonsView(
                service: lessonsService,
                history: history,
                navigationClient: navigationClient,
                showAllCourses: showAllCourses,
                showChatHistory: { selectTab(.chat) },
                showStudy: { selectTab(.study) },
                today: today,
                navigationPath: $rootNavigation.lessonsPath,
                resetSignal: rootNavigation.lessonsResetVersion,
                onSearchStateChange: { rootNavigation.setLessonsSearchActive($0) },
                offlineCache: offlineCache
            )
        case .chat:
            // 对话 Tab 通过 resetSignal 在原 NavigationStack 上清空二级路径与新建弹层，不再使用 .id() 重建栈。
            ChatView(
                service: chat.service,
                shared: chat,
                resetSignal: rootNavigation.chatResetVersion
            )
        case .me:
            // 「我的」Tab 同样具备大标题可见导航栏，通过外部 navigationPath 与 resetSignal 回到根页，消除同源双导航栏风险。
            MeView(
                client: navigationClient,
                lessonsService: lessonsService,
                history: history,
                showAllCourses: showAllCourses,
                showChatHistory: { selectTab(.chat) },
                showStudy: { selectTab(.study) },
                today: today,
                navigationPath: $rootNavigation.mePath,
                resetSignal: rootNavigation.meResetVersion,
                onNoticePresentedChange: { rootNavigation.setMeNoticePresented($0) },
                offlineCache: offlineCache,
                offlineReviewQueue: offlineReviewQueue,
                offlineReviewSync: offlineReviewSync
            )
        }
    }

    /// 点底栏时按原型回到目标根页，包括重新点击当前高亮项。学习和聊天的业务模型归根层持有。
    private func selectTab(_ tab: AppTab) {
        rootNavigation.selectTab(tab)
    }

    /// 首页“查看全部”和历史空态共用动作：清空课文 Tab 的导航路径并收起搜索态，切到「我的课程」根页。
    private func showAllCourses() {
        rootNavigation.showAllCourses()
    }

    /// 首页“开始今日学习”动作：先准备好今日闪卡队列，再重置首页与学习栈并切到「单词」Tab。
    private func startTodayStudy() {
        rootNavigation.startTodayStudy {
            // 先准备好本次闪卡，再让学习页读取队列。正在确认的答案由模型保护。
            study.startToday()
        }
    }
}

/// 根层全局撤销吐司包装器：
/// 从 `RootTabLayout` 注入的 `@Environment(\.rootTabBarBottomInset)` 读取当前有效底栏占高，
/// 与子页上报的额外底部避让（如聊天详情页输入栏）相加后传给 `AppUndoToastHost`，
/// 既保持 `Core/DesignSystem` 零耦合 `App/` 根布局，又确保吐司在底栏显示/隐藏与键盘弹出时自动精准停靠。
@MainActor
private struct RootTabUndoToastOverlay: View {
    @ObservedObject var store: AppUndoToastStore
    let extraBottomInset: CGFloat
    @Environment(\.rootTabBarBottomInset) private var rootTabBarBottomInset

    var body: some View {
        AppUndoToastHost(
            store: store,
            bottomInset: rootTabBarBottomInset + max(0, extraBottomInset)
        )
    }
}

/// 全站统一的悬浮液态玻璃底栏外壳：
/// 组合 `CapsuleTabBar`、自适应水平外边距（5 项取 15pt / ≤4 项取 24pt）、最大宽度 500pt 上限、
/// 3pt 顶部留白、62pt 胶囊和额外 8pt 避让；只有胶囊本身有可见背景。
/// 开放为同模块可见，供生产根布局、DEBUG 截图宿主与布局回归测试 100% 共享同一套实现。
struct RootTabBarDock: View {
    @Environment(\.glassBackdrop) private var backdrop
    @Environment(\.rootTabSafeBottom) private var safeBottom
    @Binding var selection: AppTab
    /// 是否启用模糊/液态玻璃与滚动边缘渐隐；设为 `false` 时强制退回不透明纯色降级（便于预览与单测验证）。
    let enableBlur: Bool

    init(selection: Binding<AppTab>, enableBlur: Bool = true) {
        self._selection = selection
        self.enableBlur = enableBlur
    }

    var body: some View {
        // Dock 底边锚定在安全区上沿，直接加正底距反而会把胶囊推高。把可下探的距离
        // 从下方移到上方（正负相抵），再单独预留 8pt，因此实测始终是胶囊高度 + 11pt。
        // 没有 Home 安全区的设备不下探，避免把按钮画到屏幕外。
        let drop = min(Tokens.TabBar.bottomSpacing, max(0, safeBottom))
        CapsuleTabBar(selection: $selection, enableBlur: enableBlur)
            .frame(maxWidth: Tokens.TabBar.maxWidth)
            .background { BottomEdgeEffectBackdrop(enableBlur: enableBlur) }
            .uiLayoutProbe("tab.capsule")
            .padding(.horizontal, Tokens.TabBar.horizontalMargin(itemCount: AppTab.allCases.count))
            .padding(.top, Tokens.TabBar.topSpacing + Tokens.TabBar.bottomSpacing + drop)
            .padding(.bottom, -drop)
            .frame(maxWidth: .infinity)
            // 同一个 UIKit 标签容器会被反复复用，选中项发生变化时不能沿用上一页的像素。
            .onChange(of: selection) { _ in backdrop?.invalidateContent() }
    }
}

/// 同时保留图文和按钮边界：前者决定着色尺寸，后者决定中心与最大宽度。
/// 两个锚点均由 SwiftUI 在本次布局中解析，转屏和 RTL 都不需要缓存旧坐标。
private struct TabBounds {
    let content: Anchor<CGRect>
    var button: Anchor<CGRect>?
}

private struct TabBoundsKey: PreferenceKey {
    static let defaultValue: [AppTab: TabBounds] = [:]

    static func reduce(value: inout [AppTab: TabBounds], nextValue: () -> [AppTab: TabBounds]) {
        value.merge(nextValue()) { _, current in current }
    }
}

/// 中心、宽、高一起插值。即使快速反向或弹簧过冲，也要对当前帧重新限位。
struct TabSelectionShape: Shape {
    var center: CGFloat
    var width: CGFloat
    var height: CGFloat
    private let maximumWidth: CGFloat

    init(button: CGRect, content: CGRect) {
        center = button.midX
        maximumWidth = max(0, button.width - Tokens.TabBar.innerPadding)
        // 大字号仍给相邻按钮留出缝隙，不能让背景重新填满整项。
        width = min(button.width - Tokens.TabBar.innerPadding, content.width + 2 * Tokens.TabBar.selectionHorizontalPadding)
        height = content.height + 2 * Tokens.TabBar.selectionVerticalPadding
    }

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(center, AnimatablePair(width, height)) }
        set {
            center = newValue.first
            width = newValue.second.first
            height = newValue.second.second
        }
    }

    func frame(in inner: CGRect) -> CGRect {
        let w = min(min(inner.width, maximumWidth), max(0, width))
        let h = max(0, min(inner.height - 2 * Tokens.TabBar.selectionClearance, height))
        let x = min(inner.maxX - w / 2, max(inner.minX + w / 2, center))
        return CGRect(x: x - w / 2, y: inner.midY - h / 2, width: w, height: h)
    }

    func path(in rect: CGRect) -> Path {
        Capsule().path(in: frame(in: rect))
    }
}

/// 按钮负责交互，唯一的选中背景放在按钮与材质之间，不随按钮的按压状态缩放。
struct CapsuleTabBar: View {
    @Binding var selection: AppTab
    /// 透传给 `AppGlassSurface` 的模糊开关，默认开启（仍受系统 `accessibilityReduceTransparency` 最高优先级门控）。
    let enableBlur: Bool
    @Environment(\.layoutDirection) private var direction
    // 在底栏局部解析主题，不改变其他业务页面使用的全局颜色令牌。
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// 记录当前正在执行微压回弹的 Tab 图标，用于触发 0.10s 压下 + 0.14s 弹回的局部缩放。
    @State private var bouncingTab: AppTab?
    @State private var bounceTask: Task<Void, Never>?

    init(selection: Binding<AppTab>, enableBlur: Bool = true) {
        self._selection = selection
        self.enableBlur = enableBlur
    }

    /// 计算当前胶囊档位，供选中态胶囊透明度与外框材质保持完全同步。
    private var renderMode: GlassRenderMode {
        GlassSurfacePolicy.resolve(
            enableBlur: enableBlur,
            reduceTransparency: reduceTransparency,
            tintAlpha: GlassSurfacePolicy.defaultTintAlpha(for: colorScheme)
        )
    }

    /// 非选中态前景不透明度：在“降低透明度”或“增强对比度”下自动提高，确保文字与图标清晰易读。
    private var inactiveForegroundOpacity: Double {
        GlassSurfacePolicy.inactiveItemOpacity(
            reduceTransparency: reduceTransparency,
            increasedContrast: colorSchemeContrast == .increased
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                Button {
                    Task { @MainActor in AppHaptics.light() }
                    triggerIconBounce(for: tab)
                    selection = tab
                } label: {
                    // 全部消费 Tokens.TabBar 单一真值：图标 21pt、图文间距 2pt、单项最小高度 54pt。
                    // 使用 minHeight 而非固定高度，开启系统 Dynamic Type 辅助大字号时自动撑高，不裁切中文标签。
                    VStack(spacing: Tokens.TabBar.itemSpacing) {
                        Image(systemName: tab.symbol(isSelected: selection == tab))
                            .font(.system(size: Tokens.TabBar.iconSize, weight: .medium))
                            .frame(height: Tokens.TabBar.iconSize)
                            .scaleEffect(bouncingTab == tab && !reduceMotion ? Tokens.Motion.tabIconPressedScale : 1.0)
                        Text(tab.title)
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .anchorPreference(key: TabBoundsKey.self, value: .bounds) { [tab: TabBounds(content: $0)] }
                    .foregroundStyle(palette.textPrimary.color.opacity(selection == tab ? 1 : inactiveForegroundOpacity))
                    // 辅助字号先撑开按钮，再画背景；这层保护边不挤占图文本身的高度。
                    .padding(.vertical, Tokens.TabBar.selectionVerticalPadding + Tokens.TabBar.selectionClearance)
                    .frame(minWidth: Tokens.TabBar.minimumTouchSize, maxWidth: .infinity)
                    .frame(minHeight: Tokens.TabBar.minimumItemHeight)
                    // 整块区域都可点击，触摸目标不会被限制为图标或文字的轮廓。
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .transformAnchorPreference(key: TabBoundsKey.self, value: .bounds) { bounds, anchor in
                    bounds[tab]?.button = anchor
                }
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
                .accessibilityIdentifier("tab.\(tab.rawValue)")
            }
        }
        .backgroundPreferenceValue(TabBoundsKey.self) { anchors in
            GeometryReader { proxy in
                if let anchors = anchors[selection], let button = anchors.button {
                    let fill = GlassSurfacePolicy.selectionFill(
                        palette: palette, mode: renderMode, increasedContrast: colorSchemeContrast == .increased
                    )
                    TabSelectionShape(button: proxy[button], content: proxy[anchors.content])
                        .fill(fill.color)
                        .clipShape(Capsule())
                        .environment(\.layoutDirection, .leftToRight)
                        .appAnimation(Tokens.Motion.tabSelection, value: selection, reduceMotion: reduceMotion)
                        // 换坐标系时丢弃旧的弹簧位置；不把按钮、文字或外影放进这个遮罩。
                        .id(proxy.size.width)
                        .id(proxy.size.height)
                        .id(direction)
                        .id(reduceMotion)
                        .transition(.identity)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        // 外框内边距四边统一 4pt（54 + 4×2 = 62pt 悬浮胶囊本体），再接入三档自适应液态玻璃材质修饰器。
        .padding(Tokens.TabBar.innerPadding)
        .appGlassCapsule(enableBlur: enableBlur)
        .onDisappear {
            bounceTask?.cancel()
            bounceTask = nil
            bouncingTab = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("主导航")
    }

    /// 触发 Tab 图标微压回弹：`1.0 → 0.87 (0.10s) → 1.0 (0.14s)`（总计 0.24s）。
    /// 开启「减弱动态效果」时完全跳过缩放，仅保留即时选中切换与触觉确认。
    private func triggerIconBounce(for tab: AppTab) {
        bounceTask?.cancel()
        bounceTask = nil
        guard !reduceMotion else {
            bouncingTab = nil
            return
        }
        withAppAnimation(.easeOut(duration: Tokens.Motion.tabIconPressDownDuration), reduceMotion: reduceMotion) {
            bouncingTab = tab
        }
        let downNanoseconds = UInt64(Tokens.Motion.tabIconPressDownDuration * 1_000_000_000)
        bounceTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: downNanoseconds) } catch { return }
            guard !Task.isCancelled else { return }
            withAppAnimation(.easeOut(duration: Tokens.Motion.tabIconPressUpDuration), reduceMotion: reduceMotion) {
                bouncingTab = nil
            }
            bounceTask = nil
        }
    }
}

#if DEBUG
/// 仅供 XCTest 端到端导航回归测试使用的轻量驱动器：
/// 直接转发到真实挂载中的 `RootTabView.selectTab(_:)`、`showAllCourses()` 与 `startTodayStudy()`，
/// 同时暴露 `homeNavigation` 与 `rootNavigation` 只读访问，便于模拟器容器测试断言底层结构不变量。
@MainActor
final class RootTabTestDriver {
    private var selectTabHandler: ((AppTab) -> Void)?
    private var showAllCoursesHandler: (() -> Void)?
    private var startTodayStudyHandler: (() -> Void)?
    private var currentTabReader: (() -> AppTab)?
    private var homeNavigationReader: (() -> HomeNavigationState)?
    private var rootNavigationReader: (() -> RootTabNavigationState)?

    /// 标记是否已经与挂载中的 `RootTabView` 完成绑定。
    var isReady: Bool { selectTabHandler != nil }

    /// 读取 `RootTabView` 当前真实选中的 Tab。
    var currentTab: AppTab? { currentTabReader?() }

    /// 读取 `RootTabView` 当前真实持有的首页导航状态机。
    var homeNavigation: HomeNavigationState? { homeNavigationReader?() }

    /// 读取 `RootTabView` 当前真实持有的全站根 Tab 导航状态机。
    var rootNavigation: RootTabNavigationState? { rootNavigationReader?() }

    func bind(
        selectTab: @escaping (AppTab) -> Void,
        showAllCourses: @escaping () -> Void,
        startTodayStudy: @escaping () -> Void = {},
        currentTab: @escaping () -> AppTab,
        homeNavigation: (() -> HomeNavigationState)? = nil,
        rootNavigation: (() -> RootTabNavigationState)? = nil
    ) {
        self.selectTabHandler = selectTab
        self.showAllCoursesHandler = showAllCourses
        self.startTodayStudyHandler = startTodayStudy
        self.currentTabReader = currentTab
        self.homeNavigationReader = homeNavigation
        self.rootNavigationReader = rootNavigation
    }

    func selectTab(_ tab: AppTab) {
        selectTabHandler?(tab)
    }

    func showAllCourses() {
        showAllCoursesHandler?()
    }

    func startTodayStudy() {
        startTodayStudyHandler?()
    }
}

/// 组件预览不连接网络：把真实组件放到一屏，便于在 Xcode 核对明暗外观与点击反馈。
/// 它不是业务入口，也不替代 Simulator 中的登录、查词与聊天页面验收。
private struct GlobalComponentsPreview: View {
    @State private var selection: AppTab = .home
    @State private var message = "Hello"
    var enableBlur: Bool = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                Text("组件预览")
                    .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3)
                VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    Text("练习卡片")
                    Text("继续按自己的节奏练习英语。")
                    Button("开始练习") { }
                        .buttonStyle(.appPrimary)
                    Button("稍后练习") { }
                        .buttonStyle(.appSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .speakerCard()
                TextField("输入英文消息", text: $message, axis: .vertical)
                    .lineLimit(1...5)
                    .speakerInputStyle(label: "消息")
                Button("暂不可用") { }
                    .buttonStyle(.appPrimary)
                    .disabled(true)
            }
            .padding(Tokens.Spacing.md)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // 直接复用全站统一的悬浮液态玻璃底栏外壳，检查滚动透底与选中胶囊滑动。
            RootTabBarDock(selection: $selection, enableBlur: enableBlur)
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .background(Tokens.Colors.background.ignoresSafeArea(.container, edges: .bottom))
    }
}

struct GlobalComponents_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            GlobalComponentsPreview()
                .preferredColorScheme(.light)
                .previewDisplayName("Speaker 组件 · 浅色")
            GlobalComponentsPreview()
                .preferredColorScheme(.dark)
                .previewDisplayName("Speaker 组件 · 深色")
            GlobalComponentsPreview(enableBlur: false)
                .preferredColorScheme(.light)
                .previewDisplayName("Speaker 组件 · 不透明降级")
            GlobalComponentsPreview()
                .environment(\.dynamicTypeSize, .accessibility3)
                .previewDisplayName("Speaker 组件 · 辅助大字号")
        }
    }
}
#endif

// 在 macOS 的 Xcode 预览中可快速对照明暗两套资源；不要求运行网络服务。
struct RootTabView_Previews: PreviewProvider {
    @MainActor static var previews: some View {
        // 让设置页在预览中也能找到会话依赖；内存存储不影响真实登录凭据。
        let store = InMemoryTokenStore()
        let session = AuthSession(tokenStore: store, service: AuthService(client: APIClient(tokenStore: store)))
        Group {
            RootTabView(service: StudyService(client: APIClient(tokenStore: store))).preferredColorScheme(.light)
            RootTabView(service: StudyService(client: APIClient(tokenStore: store))).preferredColorScheme(.dark)
        }
        .environmentObject(session)
    }
}

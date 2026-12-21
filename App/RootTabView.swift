import SwiftUI

/// TabView 负责页面与选中状态，底部的自定义视图只负责绘制和切换 Tab。
@MainActor
struct RootTabView: View {
    @State private var selection: AppTab = .home
    // 首页导航栈由集中状态机管理：内部保留 NavigationPath 与强类型镜像栈，并通过 stackID 精确重建 HomeView 内部 NavigationStack，
    // 既能在返回首页根页时彻底清理底层 UINavigationController 状态，又不会销毁 HomeView 的 @StateObject 数据缓存。
    @StateObject private var homeNavigation: HomeNavigationState
    @State private var studyNavigationID = UUID()
    @State private var chatNavigationID = UUID()
    @State private var meNavigationID = UUID()
    // 录音覆盖层属于所有 Tab 的共同祖先，绘制时不会改变下方输入按钮的尺寸和触摸归属。
    @State private var recordingPresentation: ChatRecordingOverlaySource?
    // “查看全部”必须回到课程列表，即使课文 Tab 之前停留在某篇正文中。
    @State private var coursesNavigationID = UUID()
    @StateObject private var today: TodayModel
    @StateObject private var study: StudyModel
    @ObservedObject private var history: LessonHistoryStore
    // 课程和学习共用同一个 APIClient；LessonsService 将延迟保存绑定到本次登录。
    @State private var lessonsService: LessonsService
    // 聊天服务同样属于本次登录；旧页面不能在换账号后借用新凭据读取历史。
    @StateObject private var chat: ChatListModel
    // 首页和“我的”共享本次登录的客户端；路由延迟创建服务时，也不能借用新账号凭据。
    @State private var navigationClient: APIClient
    #if DEBUG
    /// 仅供 XCTest 端到端导航回归测试挂载的控制器引用，用于驱动真实的 `selectTab` 与 `showAllCourses`。
    private let testDriver: RootTabTestDriver?
    #endif

    /// 根 Tab 持有本次登录的业务模型；退出登录后整棵视图移除，下一次登录创建全新队列。
    /// `homeNavigation` 默认内部创建，允许单元测试传入外部观测实例进行导航状态断言。
    init(
        service: StudyService,
        history: LessonHistoryStore? = nil,
        homeNavigation: HomeNavigationState? = nil
    ) {
        // 生产环境由 AuthSession 注入；空历史仅供未登录预览使用。
        let history = history ?? LessonHistoryStore()
        self.history = history
        _homeNavigation = StateObject(wrappedValue: homeNavigation ?? HomeNavigationState())
        _today = StateObject(wrappedValue: TodayModel(service: service))
        _study = StateObject(wrappedValue: StudyModel(service: service))
        _lessonsService = State(initialValue: LessonsService(client: service.client, history: history))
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
        initialTab: AppTab,
        initialHomePages: [HomePage] = [],
        initialStudyMode: StudyModel.Mode = .flashcard,
        autoFlipFirstStudyCard: Bool = false,
        homeNavigation: HomeNavigationState? = nil,
        testDriver: RootTabTestDriver? = nil
    ) {
        let history = history ?? LessonHistoryStore()
        self.history = history
        _selection = State(initialValue: initialTab)
        _homeNavigation = StateObject(
            wrappedValue: homeNavigation ?? HomeNavigationState(
                initialPages: initialHomePages,
                initialHighlightedTab: initialHomePages.last?.tab ?? initialTab
            )
        )
        _today = StateObject(wrappedValue: TodayModel(service: service))
        let studyModel = StudyModel(service: service)
        studyModel.configureDebugSeed(mode: initialStudyMode, autoFlipFirstCard: autoFlipFirstStudyCard)
        _study = StateObject(wrappedValue: studyModel)
        _lessonsService = State(initialValue: LessonsService(client: service.client, history: history))
        _chat = StateObject(wrappedValue: ChatListModel(service: ChatService(client: service.client)))
        _navigationClient = State(initialValue: service.client.scopedToCurrentSession())
        self.testDriver = testDriver
    }
    #endif

    var body: some View {
        RootTabLayout {
            // 使用显式 5 个静态分支替代动态 ForEach，让 UITabBarController 底层 5 个子控制器身份完全固定，
            // 避免切页或状态刷新时误触发额外的子控制器重建与 transitionFromViewController 竞态。
            TabView(selection: $selection) {
                tabContent(.home)
                tabContent(.study)
                tabContent(.chat)
                tabContent(.lessons)
                tabContent(.me)
            }
            // 根容器也明确隐藏系统栏，避免导航栈首次挂载或键盘改变安全区时恢复系统栏占位。
            // 子页面上的声明继续保留，确保切换 Tab 后同样生效。
            .toolbar(.hidden, for: .tabBar)
        } bar: {
            // 底栏由根 VStack 实际分配高度，不再依赖 TabView 向导航栈传递底部 inset。
            // 全站五个 Tab 共用同一套原型尺寸和外边距，切页（含“开始今日学习”）时高度和图标不再跳变。
            CapsuleTabBar(selection: Binding(get: { selection == .home ? homeNavigation.highlightedTab : selection },
                                             set: selectTab))
                .padding(.horizontal, 14)
                .padding(.top, 5)
                .background(Tokens.Colors.background)
        }
        .onPreferenceChange(ChatRecordingOverlaySourceKey.self) { recordingPresentation = $0 }
        .overlay {
            if let presentation = recordingPresentation {
                ChatRecordingOverlay(model: presentation.model)
                    .ignoresSafeArea()
            }
        }
        #if DEBUG
        .onAppear {
            testDriver?.bind(
                selectTab: { selectTab($0) },
                showAllCourses: { showAllCourses() },
                currentTab: { selection }
            )
        }
        #endif
    }

    /// 首页与学习 Tab 共用同一份聚合页依赖，确保单词中心、今日学习摘要、学习历史和正在进行的闪卡队列始终同步。
    /// 这里传入 chat.service（由本次登录持有的 ChatListModel 提供），避免换账号后串用旧凭据；
    /// 跨 Tab 跳转回调统一走 selectTab，顺带重置目标导航栈并清理首页二级路径。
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
            showStudy: { selectTab(.study) }
        )
    }

    /// 为静态 5 分支 `TabView` 统一包装 `.tag`、`.tabItem` 与隐藏系统 TabBar 声明。
    private func tabContent(_ tab: AppTab) -> some View {
        page(for: tab)
            .tag(tab)
            .tabItem {
                Label(tab.title, systemImage: tab.symbol)
            }
            // iOS 16 支持隐藏系统 TabBar；每个子页面都声明，切页时不会恢复系统栏。
            .toolbar(.hidden, for: .tabBar)
    }

    @ViewBuilder
    private func page(for tab: AppTab) -> some View {
        switch tab {
        case .home:
            // 保留 P1 首页完整路由：首页与练习中心在 homeNavigation 中推入二级页面，并联动底栏高亮。
            HomeView(model: today, service: lessonsService, history: history, study: study, chat: chat,
                     navigationClient: navigationClient, navigation: homeNavigation,
                     showAllCourses: showAllCourses, showChatHistory: { selectTab(.chat) }) {
                // 先准备好本次闪卡，再让学习页读取队列。正在确认的答案由模型保护。
                study.startToday()
                homeNavigation.resetToRoot()
                var resetTransaction = Transaction(animation: nil)
                resetTransaction.disablesAnimations = true
                withTransaction(resetTransaction) {
                    studyNavigationID = UUID()
                }
                withTransaction(Transaction(animation: nil)) {
                    selection = .study
                }
            }
        case .study:
            // 学习 Tab 注入共享聚合依赖，支持从顶栏/工具弹层/拼写快捷入口进入 P2 单词中心；
            // 同时保留 .id(studyNavigationID)，确保点击底栏“单词”Tab 可回到学习根页而不重置业务模型。
            StudyView(model: study, hubs: hubDependencies)
                .id(studyNavigationID)
        case .lessons:
            // 注入与首页/“我的”同一登录代次的导航依赖，打通“我的课程”右上角“学习历史”入口及其子路由。
            LessonsView(
                service: lessonsService,
                history: history,
                navigationClient: navigationClient,
                showAllCourses: showAllCourses,
                showChatHistory: { selectTab(.chat) },
                showStudy: { selectTab(.study) },
                today: today
            )
            .id(coursesNavigationID)
        case .chat: ChatView(service: chat.service, shared: chat).id(chatNavigationID)
        case .me:
            // 同时保留 P10 的学习 Tab 跳转与今日摘要依赖，以及 P1 的 meNavigationID 根页重置能力。
            MeView(
                client: navigationClient,
                lessonsService: lessonsService,
                history: history,
                showAllCourses: showAllCourses,
                showChatHistory: { selectTab(.chat) },
                showStudy: { selectTab(.study) },
                today: today
            )
            .id(meNavigationID)
        }
    }

    /// 点底栏时按原型回到目标根页，包括重新点击当前高亮项。学习和聊天的业务模型归根层持有。
    private func selectTab(_ tab: AppTab) {
        CrashLogStore.shared.recordBreadcrumb("tab:\(tab.rawValue)")
        // 先安全重置首页导航栈（已在首页根页时完全幂等，不会无意义重建 NavigationStack）。
        homeNavigation.resetToRoot()
        // 其余 4 个 Tab 的导航栈 ID 替换同样禁用隐式动画，避免 CapsuleTabBar 的 300ms 胶囊动画
        // 泄漏到 UITabBarController transitionFromViewController 与 UINavigationBar 布局事务中。
        var resetTransaction = Transaction(animation: nil)
        resetTransaction.disablesAnimations = true
        withTransaction(resetTransaction) {
            switch tab {
            case .home: break
            case .study: studyNavigationID = UUID()
            case .lessons: coursesNavigationID = UUID()
            case .chat: chatNavigationID = UUID()
            case .me: meNavigationID = UUID()
            }
        }
        // Tab 切换本身使用无动画事务，防止底层 UINavigationController 在 viewDidMoveToWindow 中发生栏状态竞态；
        // 底部 CapsuleTabBar 自身的胶囊平移仍由其内部的 `.animation(..., value: selection)` 正常驱动。
        withTransaction(Transaction(animation: nil)) {
            selection = tab
        }
    }

    /// 首页“查看全部”和历史空态共用动作；更换身份会重建课文 Tab 的导航栈，
    /// 即使该 Tab 原先停在正文，点击“选择课文”也会回到课程列表供用户重新选择。
    private func showAllCourses() {
        CrashLogStore.shared.recordBreadcrumb("tab:lessons.allCourses")
        // 切去“课文”Tab 前一并清理首页栈残留（例如无阅读历史从练习中心触发阅读/听力跳转时残留的练习中心页），
        // 防止之后点底部“首页”Tab 切回时旧栈 pop 与 UITabBarController 过渡并发冲突。
        homeNavigation.resetToRoot()
        var resetTransaction = Transaction(animation: nil)
        resetTransaction.disablesAnimations = true
        withTransaction(resetTransaction) {
            coursesNavigationID = UUID()
        }
        withTransaction(Transaction(animation: nil)) {
            selection = .lessons
        }
    }
}

/// 使用同一个 geometry ID，让 SwiftUI 将旧位置的选中胶囊平滑移动到新位置。
/// 开放为同模块可见，供 DEBUG 截图路由宿主复用完全一致的底部胶囊栏外壳。
struct CapsuleTabBar: View {
    @Binding var selection: AppTab
    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                Button {
                    selection = tab
                } label: {
                    // 按原型 dock 规范统一全站尺寸：图标 22pt、图文间距 2pt、每项最小高度 50pt。
                    // 使用最小高度而非固定高度，开启系统大字号时会自动撑高，不会裁掉中文标签。
                    VStack(spacing: 2) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 22, weight: .medium))
                        Text(tab.title)
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    // 选中态使用 Speaker 主蓝 + 蓝面胶囊；非选中态降低主文字透明度，层次分明且在明暗模式下都清晰可读。
                    .foregroundStyle(selection == tab ? Tokens.Colors.primary : Tokens.Colors.textPrimary.opacity(0.65))
                    .frame(minWidth: Tokens.TabBar.minimumTouchSize, maxWidth: .infinity)
                    .frame(minHeight: 50)
                    .background {
                        if selection == tab {
                            Capsule()
                                .fill(Tokens.Colors.surfaceBlue)
                                .matchedGeometryEffect(id: "selected-tab", in: selectionNamespace)
                        }
                    }
                    // 整块区域都可点击，触摸目标不会被限制为图标或文字的轮廓。
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(selection == tab ? .isSelected : [])
                .accessibilityIdentifier("tab.\(tab.rawValue)")
            }
        }
        // 外框内边距四边统一 5pt，并叠加 1pt 边框线（strokeBorder 画在形状内侧，不会撑大尺寸或被裁切）。
        .padding(5)
        .background(Tokens.Colors.card, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Tokens.Colors.border, lineWidth: 1)
        }
        // 动画限定在导航栏内；开启“减弱动态效果”时立即切换，避免横向滑动。
        .animation(reduceMotion ? nil : Tokens.Motion.tabSelection, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("主导航")
    }
}

#if DEBUG
/// 仅供 XCTest 端到端导航回归测试使用的轻量驱动器：
/// 直接转发到真实挂载中的 `RootTabView.selectTab(_:)` 与 `showAllCourses()`，不复制任何生产导航逻辑。
@MainActor
final class RootTabTestDriver {
    private var selectTabHandler: ((AppTab) -> Void)?
    private var showAllCoursesHandler: (() -> Void)?
    private var currentTabReader: (() -> AppTab)?

    /// 标记是否已经与挂载中的 `RootTabView` 完成绑定。
    var isReady: Bool { selectTabHandler != nil }

    /// 读取 `RootTabView` 当前真实选中的 Tab。
    var currentTab: AppTab? { currentTabReader?() }

    func bind(
        selectTab: @escaping (AppTab) -> Void,
        showAllCourses: @escaping () -> Void,
        currentTab: @escaping () -> AppTab
    ) {
        self.selectTabHandler = selectTab
        self.showAllCoursesHandler = showAllCourses
        self.currentTabReader = currentTab
    }

    func selectTab(_ tab: AppTab) {
        selectTabHandler?(tab)
    }

    func showAllCourses() {
        showAllCoursesHandler?()
    }
}

/// 组件预览不连接网络：把真实组件放到一屏，便于在 Xcode 核对明暗外观与点击反馈。
/// 它不是业务入口，也不替代 Simulator 中的登录、查词与聊天页面验收。
private struct GlobalComponentsPreview: View {
    @State private var selection: AppTab = .home
    @State private var message = "Hello"

    var body: some View {
        VStack(spacing: Tokens.Spacing.md) {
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
            }
            // 直接复用实际导航栏，点击五个入口可以检查选中胶囊是否正确滑动。
            CapsuleTabBar(selection: $selection)
        }
        .padding(Tokens.Spacing.md)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .background(Tokens.Colors.background)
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

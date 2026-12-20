import SwiftUI

/// TabView 负责页面与选中状态，底部的自定义视图只负责绘制和切换 Tab。
@MainActor
struct RootTabView: View {
    @State private var selection: AppTab = .home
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
    @State private var chatService: ChatService
    // 首页和“我的”共享本次登录的客户端；路由延迟创建服务时，也不能借用新账号凭据。
    @State private var navigationClient: APIClient

    /// 根 Tab 持有本次登录的业务模型；退出登录后整棵视图移除，下一次登录创建全新队列。
    init(service: StudyService, history: LessonHistoryStore? = nil) {
        // 生产环境由 AuthSession 注入；空历史仅供未登录预览使用。
        let history = history ?? LessonHistoryStore()
        self.history = history
        _today = StateObject(wrappedValue: TodayModel(service: service))
        _study = StateObject(wrappedValue: StudyModel(service: service))
        _lessonsService = State(initialValue: LessonsService(client: service.client, history: history))
        _chatService = State(initialValue: ChatService(client: service.client))
        _navigationClient = State(initialValue: service.client.scopedToCurrentSession())
    }

    var body: some View {
        RootTabLayout {
            TabView(selection: $selection) {
                ForEach(AppTab.allCases) { tab in
                    page(for: tab)
                        .tag(tab)
                        .tabItem {
                            Label(tab.title, systemImage: tab.symbol)
                        }
                        // iOS 16 支持隐藏系统 TabBar；每个子页面都声明，切页时不会恢复系统栏。
                        .toolbar(.hidden, for: .tabBar)
                }
            }
            // 根容器也明确隐藏系统栏，避免导航栈首次挂载或键盘改变安全区时恢复系统栏占位。
            // 子页面上的声明继续保留，确保切换 Tab 后同样生效。
            .toolbar(.hidden, for: .tabBar)
        } bar: {
            // 底栏由根 VStack 实际分配高度，不再依赖 TabView 向导航栈传递底部 inset。
            CapsuleTabBar(selection: $selection)
                .padding(.horizontal, Tokens.Spacing.md)
                // 外侧仅保留上方间距，胶囊底边直接贴住 Home 指示条安全区上沿。
                // 不用 offset 或忽略安全区，避免视觉下移后点击区域仍留在旧位置。
                .padding(.top, Tokens.Spacing.xxs)
                .background(Tokens.Colors.background)
        }
        .onPreferenceChange(ChatRecordingOverlaySourceKey.self) { recordingPresentation = $0 }
        .overlay {
            if let presentation = recordingPresentation {
                ChatRecordingOverlay(model: presentation.model)
                    .ignoresSafeArea()
            }
        }
    }

    /// 首页与学习 Tab 共用同一份聚合页依赖，确保单词中心、今日学习摘要、学习历史和正在进行的闪卡队列始终同步。
    private var hubDependencies: LearningHubDependencies {
        LearningHubDependencies(
            client: navigationClient,
            today: today,
            study: study,
            lessons: lessonsService,
            history: history,
            chat: chatService,
            dictionary: lessonsService.dictionaryService,
            showAllCourses: showAllCourses,
            showChatHistory: { selection = .chat },
            showStudy: { selection = .study }
        )
    }

    @ViewBuilder
    private func page(for tab: AppTab) -> some View {
        switch tab {
        case .home:
            // 两个 hub 使用当前登录已持有的依赖；从 hub 打开闪卡仍操作学习 Tab 的同一个模型。
            // 词典服务由已有课文服务提供，继续使用绑定当前登录的客户端；根视图没有独立的同名属性。
            HomeView(model: today, service: lessonsService, history: history,
                     hubs: hubDependencies,
                     navigationClient: navigationClient, showAllCourses: showAllCourses,
                     showChatHistory: { selection = .chat }) { scope in
                // 同范围保留当前进度；待确认提交禁止切换范围，但仍可返回该卡重试。
                study.open(scope: scope)
                selection = .study
            }
        case .study:
            // 学习 Tab 注入同一份依赖，点击“单词中心”或“单词工具”内入口时直接复用共享队列与账号会话。
            StudyView(model: study, hubs: hubDependencies)
        case .lessons:
            LessonsView(service: lessonsService, history: history)
                .id(coursesNavigationID)
        case .chat: ChatView(service: chatService)
        case .me:
            MeView(
                client: navigationClient,
                lessonsService: lessonsService,
                history: history,
                showAllCourses: showAllCourses,
                showChatHistory: { selection = .chat },
                showStudy: { selection = .study },
                today: today
            )
        }
    }

    /// 首页“查看全部”和历史空态共用动作；更换身份会重建课文 Tab 的导航栈，
    /// 即使该 Tab 原先停在正文，点击“选择课文”也会回到课程列表供用户重新选择。
    private func showAllCourses() {
        coursesNavigationID = UUID()
        selection = .lessons
    }
}

/// 使用同一个 geometry ID，让 SwiftUI 将旧位置的选中胶囊平滑移动到新位置。
private struct CapsuleTabBar: View {
    @Binding var selection: AppTab
    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases) { tab in
                Button {
                    selection = tab
                } label: {
                    VStack(spacing: Tokens.Spacing.xxs) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: Tokens.TabBar.iconSize, weight: .medium))
                        Text(tab.title)
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    // 图标缩为 18pt、选中胶囊最小高缩为 46pt，但整块点击区域仍不小于 44pt。
                    // 使用最小高度而非固定高度，大字号可以自然撑高底栏，不会裁掉中文标签。
                    .foregroundStyle(selection == tab ? Tokens.Colors.primary : Tokens.Colors.textPrimary)
                    .frame(minWidth: Tokens.TabBar.minimumTouchSize, maxWidth: .infinity)
                    .frame(minHeight: Tokens.TabBar.minimumItemHeight)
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
        // 横向留白保持 8pt，上下留白从 8pt 减为 4pt；根层外侧上下留白也同样减半。
        .padding(.horizontal, Tokens.Spacing.xs)
        .padding(.vertical, Tokens.Spacing.xxs)
        .background(Tokens.Colors.card, in: Capsule())
        // 动画限定在导航栏内；开启“减弱动态效果”时立即切换，避免横向滑动。
        .animation(reduceMotion ? nil : Tokens.Motion.tabSelection, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("主导航")
    }
}

#if DEBUG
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

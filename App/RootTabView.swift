import SwiftUI

/// TabView 负责页面与选中状态，底部的自定义视图只负责绘制和切换 Tab。
@MainActor
struct RootTabView: View {
    @State private var selection: AppTab = .home
    @StateObject private var today: TodayModel
    @StateObject private var study: StudyModel
    // 课程和学习共用同一个 APIClient；LessonsService 将延迟保存绑定到本次登录。
    @State private var lessonsService: LessonsService
    // 聊天服务同样属于本次登录；旧页面不能在换账号后借用新凭据读取历史。
    @State private var chatService: ChatService
    // 词典服务保留当前登录代次，切账号后旧查词和发音不能使用新账号凭据。
    @State private var dictionaryService: DictionaryService

    /// 根 Tab 持有本次登录的业务模型；退出登录后整棵视图移除，下一次登录创建全新队列。
    init(service: StudyService) {
        _today = StateObject(wrappedValue: TodayModel(service: service))
        _study = StateObject(wrappedValue: StudyModel(service: service))
        _lessonsService = State(initialValue: LessonsService(client: service.client))
        _chatService = State(initialValue: ChatService(client: service.client))
        _dictionaryService = State(initialValue: DictionaryService(client: service.client))
    }

    var body: some View {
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
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // safeAreaInset 会为导航栏预留空间，正文不会被覆盖，也会避开 Home 指示条。
            CapsuleTabBar(selection: $selection)
                .padding(.horizontal, Tokens.Spacing.md)
                .padding(.vertical, Tokens.Spacing.xs)
                .background(Tokens.Colors.background)
        }
    }

    @ViewBuilder
    private func page(for tab: AppTab) -> some View {
        switch tab {
        case .home:
            HomeView(model: today) { scope in
                // 同范围保留当前进度；待确认提交禁止切换范围，但仍可返回该卡重试。
                study.open(scope: scope)
                selection = .study
            }
        case .study: StudyView(model: study)
        case .lessons: LessonsView(service: lessonsService)
        case .chat: ChatView(service: chatService)
        case .dictionary: DictionaryView(service: dictionaryService)
        }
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
                    .foregroundStyle(selection == tab ? Tokens.Colors.onPrimary : Tokens.Colors.textSecondary)
                    .frame(minWidth: Tokens.TabBar.minimumTouchSize, maxWidth: .infinity)
                    .frame(minHeight: Tokens.TabBar.minimumItemHeight)
                    .background {
                        if selection == tab {
                            Capsule()
                                .fill(Tokens.Colors.primary)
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
        .padding(Tokens.Spacing.xs)
        .background(Tokens.Colors.card, in: Capsule())
        // 动画限定在导航栏内；开启“减弱动态效果”时立即切换，避免横向滑动。
        .animation(reduceMotion ? nil : Tokens.Motion.tabSelection, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("主导航")
    }
}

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

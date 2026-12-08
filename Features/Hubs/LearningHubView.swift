import SwiftUI

/// 所有依赖由 RootTabView 注入，复用同一登录的客户端、课文历史和正式学习队列。
/// 这里不创建新的 StudyModel，避免同一个词在两个互不知情的队列中被重复评分。
@MainActor
struct LearningHubDependencies {
    let today: TodayModel
    let study: StudyModel
    let lessons: LessonsService
    let history: LessonHistoryStore
    let chat: ChatService
    let dictionary: DictionaryService
}

/// hub 本身复用首页的导航栈；进入功能时用弹层承载该功能，关闭后仍停在原 hub。
/// 现有课文、聊天和学习页已经自带导航栈，独立弹层可避免在首页栈里再嵌套一层导航栈。
@MainActor
struct LearningHubView: View {
    let hub: LearningHub
    let dependencies: LearningHubDependencies
    @StateObject private var navigation = HubNavigation()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                if hub == .words {
                    WordsTodayCard(model: dependencies.today)
                }
                ForEach(hub.routes) { route in
                    Button {
                        navigation.open(route, study: dependencies.study)
                    } label: {
                        HubCard(title: route.title, subtitle: route.subtitle, symbol: route.symbol)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hub.\(hub.rawValue).\(route.rawValue)")
                }
            }
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .navigationTitle(hub.title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("hub.\(hub.rawValue)")
        .sheet(item: $navigation.presentedRoute, onDismiss: refreshSummaryAfterReturn) { route in
            HubDestinationSheet(hub: hub, route: route, dependencies: dependencies,
                                studyNotice: navigation.studyNotice, close: navigation.dismiss)
        }
        .task {
            if hub == .words { await dependencies.today.refresh() }
        }
    }

    private func refreshSummaryAfterReturn() {
        // 返回词汇工具后重新读取只读摘要，让学习产生的额度变化出现在今日计划中。
        // 下拉关闭与显式返回都会经过 onDismiss，二者不会分别触发两次刷新。
        if hub == .words {
            Task { await dependencies.today.refresh() }
        }
    }
}

/// 返回按钮放在功能导航栈之外：即使用户已经进入课程、聊天或词书的二级页面，也能返回 hub。
/// 功能页自己的返回按钮仍只退一级，弹层下拉关闭也会保留首页与 hub 的位置。
@MainActor
struct HubDestinationSheet: View {
    let hub: LearningHub
    let route: HubRoute
    let dependencies: LearningHubDependencies
    let studyNotice: String?
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Button(action: close) {
                    Label("返回\(hub.title)", systemImage: "chevron.down")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .accessibilityIdentifier("hub.return")
                if route == .reading || route == .listening {
                    // 听力没有独立列表或自动切换模式的参数，说明现有路径，不暗中改动用户的盲听偏好。
                    Text(route.subtitle)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                }
                if let studyNotice {
                    Text(studyNotice)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .accessibilityIdentifier("hub.study.notice")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tokens.Spacing.md)
            if route.destination.providesNavigationStack {
                destination
            } else {
                // 无导航容器的旧页面需要一个栈，才能继续使用页面内的 NavigationLink 与系统返回。
                NavigationStack { destination }
            }
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
    }

    @ViewBuilder
    private var destination: some View {
        switch route.destination {
        case .lessons:
            LessonsView(service: dependencies.lessons, history: dependencies.history)
        case .grammar:
            GrammarView(service: dependencies.study.grammarService)
        case .speaking:
            SpeakingTasksView(service: dependencies.study.speakingTasksService)
        case .chat:
            ChatView(service: dependencies.chat)
        case .matching:
            MatchingView(service: dependencies.study.matchingService)
        case .history:
            // 通用学习历史页尚未合入；此处不把聊天历史、口语记录或学习统计冒充学习历史。
            VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                Text("学习历史")
                    .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
                Text("学习历史即将上线。你可以返回练习，继续选择课文或其他练习。")
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .speakerCard()
            .padding(Tokens.Spacing.xl)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Tokens.Colors.background)
            .navigationTitle("学习历史")
            .accessibilityIdentifier("hub.history.placeholder")
        case .study:
            StudyView(model: dependencies.study)
        case .wordbook:
            WordbookView(service: dependencies.study.wordbookService)
        case .notebook:
            NotebookView(service: dependencies.study.notebookService)
        case .dictionary:
            // 词典已经拆出不带导航栈的内容页；开启标签浏览，保持与词典 Tab 相同的功能入口。
            DictionaryLookupView(service: dependencies.dictionary, showsTagBrowsing: true)
        }
    }
}

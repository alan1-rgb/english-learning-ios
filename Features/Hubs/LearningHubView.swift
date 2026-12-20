import SwiftUI

/// 两个练习网格只发出入口动作，由首页的同一导航栈负责跳转。
/// 这样从练习中心打开阅读器再返回，下面仍然是练习中心。
struct PracticeCenterView: View {
    let open: (HubRoute) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 22))
                        .foregroundStyle(Tokens.Colors.primary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("返回")
                .accessibilityIdentifier("hub.practice.back")
                .keyboardShortcut(.cancelAction)
                .frame(width: 48)
                Text(LearningHub.practice.title)
                    .designFont(17, relativeTo: .headline, weight: .bold)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity)
                // 与左侧返回按钮等宽，标题相对于整页居中。右边没有额外入口。
                Color.clear.frame(width: 48, height: 1).allowsHitTesting(false)
            }
            .padding(.horizontal, 12).frame(minHeight: 48)
            LearningScroll {
                LearningSectionTitle(title: "专项练习")
                PracticeEntryGrid(expanded: true, open: open)
                LearningSectionTitle(title: "更多练习")
                LearningGroup(items: HubRoute.practiceEntries) { route in
                    Button { open(route) } label: {
                        LearningRow(symbol: route.symbol, title: route.title, subtitle: route.subtitle)
                    }
                    .accessibilityIdentifier("hub.practice.\(route.rawValue)")
                }
            }
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .buttonStyle(LearningPressStyle())
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("hub.practice")
    }
}

/// 单词中心从学习范围菜单进入。仍共用根层的今日计划和学习队列，保留原有弹层返回方式。
@MainActor
struct WordsHubView: View {
    let today: TodayModel
    let study: StudyModel
    @StateObject private var navigation = HubNavigation()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                WordsTodayCard(model: today)
                ForEach(LearningHub.words.routes) { route in
                    Button { navigation.open(route, study: study) } label: {
                        HubCard(title: route.title, subtitle: route.subtitle, symbol: route.symbol)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hub.words.\(route.rawValue)")
                }
            }
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .navigationTitle(LearningHub.words.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .accessibilityIdentifier("hub.words")
        .task { await today.refresh() }
        .sheet(item: $navigation.presentedRoute, onDismiss: { Task { await today.refresh() } }) { route in
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Button(action: navigation.dismiss) {
                        Label("返回单词中心", systemImage: "chevron.down")
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .accessibilityIdentifier("hub.return")
                    if let notice = navigation.studyNotice {
                        Text(notice).accessibilityIdentifier("hub.study.notice")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tokens.Spacing.md)
                if case .study = route.destination {
                    // 闪卡页本身有导航栈，弹层不再套一层，避免出现两个返回栏。
                    StudyView(model: study)
                } else {
                    NavigationStack {
                        switch route.destination {
                        case .matching: MatchingView(service: study.matchingService)
                        case .wordbook: WordbookView(service: study.wordbookService)
                        case .notebook: NotebookView(service: study.notebookService)
                        case .dictionary: DictionaryLookupView(service: study.dictionaryService, showsTagBrowsing: true)
                        default: EmptyView() // 专项练习只由首页栈处理。
                        }
                    }
                }
            }
            .background(Tokens.Colors.background)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .tint(Tokens.Colors.primary)
        }
    }
}

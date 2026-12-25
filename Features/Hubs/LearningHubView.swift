import SwiftUI

/// 两个练习网格只发出入口动作，由首页的同一导航栈负责跳转。
/// 这样从练习中心打开阅读器再返回，下面仍然是练习中心。
struct PracticeCenterView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let open: (HubRoute) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 22))
                        .foregroundStyle(palette.accentText.color)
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
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .buttonStyle(LearningPressStyle())
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("hub.practice")
    }
}

/// 所有依赖由 RootTabView 注入，复用同一登录的客户端、课文历史和正式学习队列。
/// 这里不创建新的 StudyModel，避免同一个词在两个互不知情的队列中被重复评分。
@MainActor
struct LearningHubDependencies {
    /// 绑定当前登录代次的客户端，供弹层内推入学习统计、生词本、词书管理等页面复用。
    let client: APIClient
    let today: TodayModel
    let study: StudyModel
    let lessons: LessonsService
    let history: LessonHistoryStore
    let chat: ChatService
    let dictionary: DictionaryService
    /// 供聚合页内的学习历史切换回对应主 Tab（调用方需先关闭弹层再切换，避免弹层遮挡目标页）。
    let showAllCourses: () -> Void
    let showChatHistory: () -> Void
    let showStudy: () -> Void
    /// 可选离线缓存仓库与 O3 待同步评分依赖，供聚合弹层内推入 `AppDestinationView` 时透传。
    var offlineCache: OfflineCacheStore? = nil
    var offlineReviewQueue: OfflineReviewQueueStore? = nil
    var offlineReviewSync: OfflineReviewSyncCoordinator? = nil
}

/// 聚合页（主要用于 P2 单词中心）：复用外层导航栈，进入各子功能时用弹层承载，关闭后仍停在原页面。
/// 现有课文、聊天和学习页已经自带导航栈，独立弹层可避免再嵌套一层导航栈。
@MainActor
struct LearningHubView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let hub: LearningHub
    let dependencies: LearningHubDependencies
    @StateObject private var navigation = HubNavigation()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                if hub == .words {
                    // 单词中心按 P2 原型采用“今日学习主卡 + 学习方式分组 + 词汇工具分组”结构。
                    WordsTodayCard(model: dependencies.today) {
                        navigation.open(.flashcards, study: dependencies.study)
                    }
                    ForEach(hub.sections) { section in
                        wordsSectionView(section)
                    }
                } else {
                    // 非单词中心时保留独立卡片列表作为兜底展示。
                    VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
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
                }
            }
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.vertical, Tokens.Spacing.lg)
        }
        .refreshable {
            // 下拉刷新单词中心的今日学习摘要，同时保持共享 StudyModel 进度不受影响。
            if hub == .words { await dependencies.today.refresh() }
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .navigationTitle(hub.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .accessibilityIdentifier("hub.\(hub.rawValue)")
        .sheet(item: $navigation.presentedRoute, onDismiss: refreshSummaryAfterReturn) { route in
            HubDestinationSheet(hub: hub, route: route, dependencies: dependencies,
                                studyNotice: navigation.studyNotice, close: navigation.dismiss)
        }
        .task {
            if hub == .words { await dependencies.today.refresh() }
        }
    }

    /// 渲染单词中心的单个分组：卡外小标题 + 单张 Speaker 圆角灰卡 + 行间细分隔线。
    private func wordsSectionView(_ section: HubSection) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(section.title)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                .foregroundStyle(palette.textSecondary.color)
                .padding(.horizontal, Tokens.Spacing.xxs)

            VStack(spacing: 0) {
                ForEach(Array(section.routes.enumerated()), id: \.element.id) { index, route in
                    Button {
                        navigation.open(route, study: dependencies.study)
                    } label: {
                        HubGroupRow(
                            title: route.title,
                            subtitle: subtitle(for: route),
                            symbol: route.symbol
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hub.\(hub.rawValue).\(route.rawValue)")

                    if index < section.routes.count - 1 {
                        Rectangle()
                            .fill(palette.border.color)
                            .frame(height: 1)
                            .padding(.leading, Tokens.Spacing.md + 40 + Tokens.Spacing.sm)
                    }
                }
            }
            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        }
        .accessibilityIdentifier("hub.section.\(section.id)")
    }

    /// 到期复习在已读到今日摘要时动态展示待复习词数，与原型一致；未加载时回退静态说明。
    private func subtitle(for route: HubRoute) -> String {
        if route == .dueReview, dependencies.today.queue != nil {
            return "待复习 \(dependencies.today.dueCountText) 词"
        }
        return route.subtitle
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
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let hub: LearningHub
    let route: HubRoute
    let dependencies: LearningHubDependencies
    let studyNotice: String?
    let close: () -> Void
    /// 聚合弹层内无自有导航栈的子页（如学习历史）统一使用路径驱动的 `NavigationStack(path:)`。
    @State private var sheetPath = NavigationPath()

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
                // 无导航容器的页面需要一个栈，才能继续使用页面内的值类型 NavigationLink（学习历史→课文→听写/设置/查词）。
                NavigationStack(path: $sheetPath) {
                    destination
                        .navigationDestination(for: AppRoute.self) { appRoute in
                            AppDestinationView(
                                route: appRoute,
                                client: dependencies.client,
                                lessonsService: dependencies.lessons,
                                history: dependencies.history,
                                showAllCourses: closeAndOpenAllCourses,
                                showChatHistory: closeAndOpenChat,
                                showStudy: closeAndOpenStudy,
                                today: dependencies.today,
                                offlineCache: dependencies.offlineCache,
                                offlineReviewQueue: dependencies.offlineReviewQueue,
                                offlineReviewSync: dependencies.offlineReviewSync
                            )
                        }
                        .navigationDestination(for: LessonsRoute.self) { lessonsRoute in
                            switch lessonsRoute {
                            case .course(let course):
                                CourseLessonsView(
                                    course: course,
                                    service: dependencies.lessons,
                                    history: dependencies.history
                                )
                            case let .lesson(lessonId, courseId, courseTitle):
                                LessonView(
                                    lessonId: lessonId,
                                    courseId: courseId,
                                    courseTitle: courseTitle,
                                    service: dependencies.lessons
                                )
                            }
                        }
                        .navigationDestination(for: LessonReaderDestination.self) { readerDestination in
                            LessonReaderDestinationView(
                                destination: readerDestination,
                                service: dependencies.lessons
                            )
                        }
                }
                .environment(\.pushLessonReaderDestination) { readerDestination in
                    sheetPath.append(readerDestination)
                }
            }
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
    }

    @ViewBuilder
    private var destination: some View {
        switch route.destination {
        case .lessons, .reader, .dictation:
            // 阅读、听力和听写正常由 P1 首页/练习中心导航栈打开；若经弹层进入则回退到课程列表以便选课。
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
            // 无论经首页导航栈还是聚合页弹层进入，都汇合到同一个真实学习历史页；
            // 切换主 Tab 前先关闭当前弹层，避免弹层遮挡目标页。
            LearningHistoryView(
                history: dependencies.history,
                service: dependencies.lessons,
                showAllCourses: closeAndOpenAllCourses,
                showChatHistory: closeAndOpenChat,
                showStudy: closeAndOpenStudy,
                today: dependencies.today
            )
        case .study:
            // 如果是从“单词中心”打开学习页，点击“单词中心”直接关闭弹层返回，避免页面无限嵌套；
            // 如果是从其他聚合页打开，仍把共享依赖传入，以便推入单词中心。
            StudyView(
                model: dependencies.study,
                hubs: dependencies,
                onOpenWordsCenter: hub == .words ? close : nil
            )
        case .wordbook:
            WordbookView(service: dependencies.study.wordbookService)
        case .notebook:
            NotebookView(service: dependencies.study.notebookService)
        case .dictionary:
            // 词典已经拆出不带导航栈的内容页；开启标签浏览，保持与词典 Tab 相同的功能入口。
            DictionaryLookupView(service: dependencies.dictionary, showsTagBrowsing: true)
        }
    }

    /// 弹层内触发跨 Tab 跳转时先收起当前弹层，防止目标 Tab 被弹层遮住。
    private func closeAndOpenAllCourses() {
        close()
        dependencies.showAllCourses()
    }

    private func closeAndOpenChat() {
        close()
        dependencies.showChatHistory()
    }

    private func closeAndOpenStudy() {
        close()
        dependencies.showStudy()
    }
}

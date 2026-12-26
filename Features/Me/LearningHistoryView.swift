import SwiftUI

/// 直接观察登录会话的本机历史；沿用来源页导航栈（“我的”或“练习中心”），进入课文后可由系统返回此页。
/// 按原型采用：顶部四段筛选（全部 / 课文 / 单词 / 对话）+ “最近学习”单一分组卡片（或空态引导）。
@MainActor
struct LearningHistoryView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var history: LessonHistoryStore
    let service: LessonsService
    let showAllCourses: () -> Void
    let showChatHistory: () -> Void
    /// 可选传入的单词学习 Tab 切换闭包与今日摘要，不传时自动省略快捷行，兼容旧调用方。
    var showStudy: (() -> Void)? = nil
    var today: TodayModel? = nil

    @State private var selectedFilter: LearningHistoryFilter = .all

    /// 把不同来源的历史条目统一成列表元素，方便在单张圆角分组卡内自动插入精确的 1pt 分隔线。
    private enum HistoryRowItem: Identifiable {
        case lesson(LearningHistoryPresentation.Row)
        case study
        case route(AppNavigationEntry)
        case chat

        var id: String {
            switch self {
            case .lesson(let row): return "lesson.\(row.id)"
            case .study: return "words.study"
            case .route(let entry): return "route.\(entry.id)"
            case .chat: return "chat.history"
            }
        }
    }

    var body: some View {
        let presentation = LearningHistoryPresentation(entries: history.entries)
        // 根据顶部四段筛选（全部/课文/单词/对话）生成当前要在卡片中展示的条目列表。
        let items = visibleItems(from: presentation)

        ScrollView {
            // 只收紧同页各分组之间的距离，概览卡片内部仍沿用原来的布局。
            VStack(alignment: .leading, spacing: Tokens.CompactList.groupSpacing) {
                // 顶部四段筛选控件：全部 / 课文 / 单词 / 对话。
                SpeakerSegmentedControl(
                    options: LearningHistoryFilter.allCases,
                    selection: $selectedFilter,
                    title: \.title,
                    identifierPrefix: "learningHistory.filter",
                    accessibilityLabelText: "筛选学习历史类型"
                )

                VStack(alignment: .leading, spacing: Tokens.CompactList.headerSpacing) {
                    SpeakerSectionHeader(title: "最近学习")

                    if selectedFilter == .lessons, presentation.showsLessonEmptyState(for: selectedFilter) {
                        // 在“课文”筛选下无本机打开记录时，直接展示原型居中空态引导卡片。
                        emptyLessonCard(message: presentation.emptyMessage ?? "")
                    } else {
                        // 在“全部”筛选下若尚无课文记录，先展示空课文引导卡，再在下方保留单词与对话入口。
                        if presentation.showsLessonEmptyState(for: selectedFilter),
                           let message = presentation.emptyMessage {
                            emptyLessonCard(message: message)
                                .padding(.bottom, Tokens.Spacing.xs)
                        }

                        if !items.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    rowView(for: item)

                                    if index < items.count - 1 {
                                        SpeakerGroupDivider()
                                    }
                                }
                            }
                            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius))
                        }
                    }

                    // 只要当前视图包含课文分类，就保留原有快照口径说明，避免误以为是跨设备实时进度。
                    if presentation.showsLessons(for: selectedFilter) {
                        Text("仅记录此账号在本机最近打开的 100 篇课文，最近在前。状态为打开时的快照。")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Tokens.Spacing.xxs)
                            .padding(.top, Tokens.Spacing.xxs)
                    }
                }
            }
            .padding(.horizontal, Tokens.CompactList.pageGutter)
            .padding(.vertical, Tokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("学习历史")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 按当前选中的筛选类型收集分组卡片内要展示的条目，保持“课文 -> 单词 -> 对话”顺序。
    private func visibleItems(from presentation: LearningHistoryPresentation) -> [HistoryRowItem] {
        var items: [HistoryRowItem] = []

        if presentation.showsLessons(for: selectedFilter) {
            items.append(contentsOf: presentation.rows.map { .lesson($0) })
        }

        if presentation.showsWords(for: selectedFilter) {
            if showStudy != nil {
                items.append(.study)
            }
            items.append(contentsOf: AppNavigationEntry.learningHistoryEntries.map { .route($0) })
        }

        if presentation.showsChat(for: selectedFilter) {
            items.append(.chat)
        }

        return items
    }

    @ViewBuilder
    private func rowView(for item: HistoryRowItem) -> some View {
        switch item {
        case .lesson(let row):
            // 统一通过值类型 LessonsRoute 推入课文阅读页，使「我的 / 首页 / 课文 / 聚合弹层」四处
            // 全部运行在纯路径驱动的 NavigationStack(path:) 下，不再混用无值 NavigationLink。
            NavigationLink(
                value: LessonsRoute.lesson(
                    lessonId: row.id,
                    courseId: row.courseId,
                    courseTitle: "课程"
                )
            ) {
                // 严格按存储快照展示真实状态文字，绝不编造不存在的句号或课程名。
                SpeakerGroupRow(title: row.title, subtitle: row.statusText, symbol: "book")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("learningHistory.lesson.\(row.id)")

        case .study:
            Button {
                showStudy?()
            } label: {
                SpeakerGroupRow(
                    title: "单词学习",
                    subtitle: studySubtitle,
                    symbol: "rectangle.on.rectangle"
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("learningHistory.study")

        case .route(let entry):
            NavigationLink(value: entry.route) {
                SpeakerGroupRow(
                    title: entry.title,
                    subtitle: subtitle(for: entry.route),
                    symbol: entry.symbol
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("learningHistory.\(entry.id)")

        case .chat:
            // ChatView 自带导航栈，交给根视图切换现有 Tab，保留会话及未确认的消息。
            Button(action: showChatHistory) {
                SpeakerGroupRow(
                    title: "聊天记录",
                    subtitle: "回到 AI 聊天继续会话",
                    symbol: "bubble.left.and.bubble.right"
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("learningHistory.chat")
        }
    }

    /// 若已读取到今日学习摘要，则如实展示服务端今日新词数；未加载时不发起新请求，也不编造数字。
    private var studySubtitle: String {
        if let queue = today?.queue {
            return "今日新词 \(queue.newWordsUsed) / \(queue.dailyNewLimit)"
        }
        return "继续今日单词学习"
    }

    private func subtitle(for route: AppRoute) -> String {
        switch route {
        case .notebook: return "查看已收藏、错词与已掌握单词"
        case .statistics: return "查看学习概览与复习预报"
        default: return ""
        }
    }

    /// 课文为空时的居中引导卡片：复用全站统一 AppStateView（保留 P11 统一状态样式与 P10 空态文案/跳转动作）。
    private func emptyLessonCard(message: String) -> some View {
        // 这里处于 ScrollView 内而非 List 行内，保持默认的 inCard: true 即可呈现标准圆角灰卡与 230pt 最小高度；
        // 同时保留 learningHistory.empty 与 learningHistory.chooseLesson 标识，确保 UI 测试和无障碍定位稳定。
        AppStateView.empty(
            symbol: "book.closed",
            title: "暂无课文记录",
            message: message,
            actionTitle: "选择课文",
            actionIdentifier: "learningHistory.chooseLesson",
            action: showAllCourses
        )
        .accessibilityIdentifier("learningHistory.empty")
    }
}

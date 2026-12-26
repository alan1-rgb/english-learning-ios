import SwiftUI

/// “我的”页面：顶部展示只读“学习概览”卡片，下方按原型分为“学习记录 / 内容管理 / 系统”三组。
/// 所有颜色与圆角均取自 Speaker 令牌，不修改账号会话隔离与子页面业务逻辑。
@MainActor
struct MeView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let client: APIClient
    // 从根 Tab 传入同一套依赖；历史页不能另建存储，否则无法跟随账号和课文更新。
    let lessonsService: LessonsService
    let history: LessonHistoryStore
    let showAllCourses: () -> Void
    let showChatHistory: () -> Void
    /// 可选传入的切换学习 Tab 动作与今日摘要，供二级“学习历史”页的单词入口复用。
    let showStudy: (() -> Void)?
    let today: TodayModel?
    /// 账号级离线缓存仓库：供二级「离线内容」真实页面直连读取与清空当前账号缓存。
    let offlineCache: OfflineCacheStore?
    /// O3 账号级待同步评分队列：用于在「离线内容」入口行动态显示待同步副标题，并透传给二级管理页。
    let offlineReviewQueue: OfflineReviewQueueStore?
    /// O3 账号级补传协调器：透传给二级「离线内容」页用于手动同步/重试与在线状态展示。
    let offlineReviewSync: OfflineReviewSyncCoordinator?

    @StateObject private var overviewModel: MeOverviewModel
    /// 当调用方未注入外部 `navigationPath` 时回退使用的本机路径状态，保持既有调用点零改动兼容。
    @State private var localPath = NavigationPath()
    /// 点击“导入提示”等纯说明入口时弹出底部说明 Sheet；「离线内容」已走原生 NavigationLink 推入真实二级页。
    @State private var presentedNotice: AppNavigationNotice?
    /// 可选外部注入的 `NavigationPath` 绑定：由 `RootTabNavigationState` 持有，在不重建栈的前提下清空二级页面。
    private let externalNavigationPath: Binding<NavigationPath>?
    /// 外部根页重置递增信号：变化时收起底部说明弹层，不重建 `NavigationStack`。
    private let resetSignal: Int
    /// 可选回调：向根导航状态机上报底部说明弹层是否展示，确保在干净根页重复点底栏严格幂等。
    private let onNoticePresentedChange: ((Bool) -> Void)?

    init(
        client: APIClient,
        lessonsService: LessonsService,
        history: LessonHistoryStore,
        showAllCourses: @escaping () -> Void,
        showChatHistory: @escaping () -> Void,
        showStudy: (() -> Void)? = nil,
        today: TodayModel? = nil,
        navigationPath: Binding<NavigationPath>? = nil,
        resetSignal: Int = 0,
        onNoticePresentedChange: ((Bool) -> Void)? = nil,
        offlineCache: OfflineCacheStore? = nil,
        offlineReviewQueue: OfflineReviewQueueStore? = nil,
        offlineReviewSync: OfflineReviewSyncCoordinator? = nil
    ) {
        self.client = client
        self.lessonsService = lessonsService
        self.history = history
        self.showAllCourses = showAllCourses
        self.showChatHistory = showChatHistory
        self.showStudy = showStudy
        self.today = today
        self.offlineCache = offlineCache
        self.offlineReviewQueue = offlineReviewQueue
        self.offlineReviewSync = offlineReviewSync
        self.externalNavigationPath = navigationPath
        self.resetSignal = resetSignal
        self.onNoticePresentedChange = onNoticePresentedChange
        _overviewModel = StateObject(wrappedValue: MeOverviewModel(client: client))
    }

    private var pathBinding: Binding<NavigationPath> {
        externalNavigationPath ?? $localPath
    }

    var body: some View {
        NavigationStack(path: pathBinding) {
            ScrollView {
                // 只收紧同页各分组之间的距离，概览卡片内部仍沿用原来的布局。
                VStack(alignment: .leading, spacing: Tokens.CompactList.groupSpacing) {
                    overviewCard

                    // 严格按原型“学习记录 / 内容管理 / 系统”三分组展示，数据定义来自 AppNavigationEntry.meSections。
                    ForEach(AppNavigationEntry.meSections) { section in
                        sectionBlock(section)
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
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.large)
            // 首次进入自动加载顶部概览，下拉刷新可同步最新统计与收藏计数。
            .task { await overviewModel.refresh() }
            .refreshable { await overviewModel.refresh() }
            .sheet(item: $presentedNotice) { notice in
                MeNoticeSheet(notice: notice)
            }
            .onChange(of: presentedNotice != nil) { presented in
                onNoticePresentedChange?(presented)
            }
            .onChange(of: resetSignal) { _ in
                // 收到根 Tab 重置信号时收起底部说明弹层；二级页面由外部 `mePath` 清空回退，绝不重建 NavigationStack。
                if presentedNotice != nil {
                    presentedNotice = nil
                }
                onNoticePresentedChange?(false)
            }
            .navigationDestination(for: AppRoute.self) { route in
                AppDestinationView(
                    route: route,
                    client: client,
                    lessonsService: lessonsService,
                    history: history,
                    showAllCourses: showAllCourses,
                    showChatHistory: showChatHistory,
                    showStudy: showStudy,
                    today: today,
                    offlineCache: offlineCache,
                    offlineReviewQueue: offlineReviewQueue,
                    offlineReviewSync: offlineReviewSync
                )
            }
            // 学习历史进入课文改为值类型 LessonsRoute，在「我的」导航栈统一注册以保持路径驱动一致性。
            .navigationDestination(for: LessonsRoute.self) { route in
                switch route {
                case .course(let course):
                    CourseLessonsView(course: course, service: lessonsService, history: history)
                case let .lesson(lessonId, courseId, courseTitle):
                    LessonView(
                        lessonId: lessonId,
                        courseId: courseId,
                        courseTitle: courseTitle,
                        service: lessonsService
                    )
                }
            }
            // 统一承接由「我的 → 学习历史 → 课文」推出的听写、设置与查词详情值路由。
            .navigationDestination(for: LessonReaderDestination.self) { destination in
                LessonReaderDestinationView(destination: destination, service: lessonsService)
            }
        }
        // 将「我的」导航栈的推栈动作注入环境，供从学习历史打开的 LessonView 复用。
        .environment(\.pushLessonReaderDestination) { destination in
            pathBinding.wrappedValue.append(destination)
        }
    }

    /// 顶部“学习概览”卡片：标题 + 连续学习天数胶囊 + 三列大数字指标（今日新词 / 待复习 / 已收藏）。
    private var overviewCard: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            // 顶行：普通字号左右排布，辅助大字号下自动折成上下排布防止胶囊被挤压裁切。
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    overviewTitle
                    Spacer(minLength: Tokens.Spacing.xs)
                    streakBadge
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    overviewTitle
                    streakBadge
                }
            }

            // 三列大数字指标：水平空间足够时并排均布，辅助大字号下自动改为纵向堆叠防截断。
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: Tokens.Spacing.md) {
                    metricItem(value: overviewModel.newWordsText, label: "今日新词")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    metricItem(value: overviewModel.dueWordsText, label: "待复习")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    metricItem(value: overviewModel.favoriteWordsText, label: "已收藏")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    metricItem(value: overviewModel.newWordsText, label: "今日新词")
                    metricItem(value: overviewModel.dueWordsText, label: "待复习")
                    metricItem(value: overviewModel.favoriteWordsText, label: "已收藏")
                }
            }

            if overviewModel.isLoading && overviewModel.overview == nil && overviewModel.counts == nil {
                ProgressView("正在读取学习概览…")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
            }

            if let message = overviewModel.errorMessage {
                // 概览失败只在本卡片内给出轻量提示和重试，绝不阻塞用户点击下方的各项导航入口。
                HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
                    Text(message)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Tokens.Spacing.xs)
                    Button("重试") {
                        Task { await overviewModel.refresh() }
                    }
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                    .foregroundStyle(palette.accentText.color)
                    .disabled(overviewModel.isLoading)
                    .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("me.overview")
    }

    private var overviewTitle: some View {
        Text("学习概览")
            .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
            .foregroundStyle(palette.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var streakBadge: some View {
        if let text = overviewModel.streakDaysBadgeText {
            SpeakerStreakPill(text: text)
                .accessibilityIdentifier("me.overview.streak")
        }
    }

    /// 单个大数字指标项：使用等宽数字（monospacedDigit）避免刷新数字时横向跳动。
    private func metricItem(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(value)
                .designFont(Tokens.Typography.titleSize, relativeTo: .title2, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Text(label)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
        }
        .accessibilityElement(children: .combine)
    }

    /// 渲染单个分组：卡外分区标题 + 单张圆角灰卡 + 可随大字号增高的紧凑行 + 行间 1pt 分隔线。
    private func sectionBlock(_ section: AppNavigationSection) -> some View {
        VStack(alignment: .leading, spacing: Tokens.CompactList.headerSpacing) {
            SpeakerSectionHeader(title: section.title)

            VStack(spacing: 0) {
                ForEach(Array(section.entries.enumerated()), id: \.element.id) { index, entry in
                    entryRow(entry)

                    if index < section.entries.count - 1 {
                        SpeakerGroupDivider()
                    }
                }
            }
            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius))
        }
        .accessibilityIdentifier("me.section.\(section.id)")
    }

    /// 导入提示弹出底部说明弹层；离线内容及其他真实功能入口保持原生 NavigationLink 推入子页面。
    @ViewBuilder
    private func entryRow(_ entry: AppNavigationEntry) -> some View {
        if let notice = entry.route.noticeContent {
            Button {
                presentedNotice = notice
            } label: {
                SpeakerGroupRow(title: entry.title, symbol: entry.symbol)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("me.\(entry.id)")
        } else if entry.route == .offlineStatus, let offlineReviewQueue {
            NavigationLink(value: entry.route) {
                MeOfflineStatusRow(
                    title: entry.title,
                    symbol: entry.symbol,
                    reviewQueue: offlineReviewQueue
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("me.\(entry.id)")
        } else {
            NavigationLink(value: entry.route) {
                SpeakerGroupRow(title: entry.title, symbol: entry.symbol)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("me.\(entry.id)")
        }
    }
}

/// 单独观察待同步评分队列的「离线内容」入口行：
/// 仅当 `pendingCount > 0` 时动态显示 `待同步 N 条评分` 副标题，为 0 时保持无副标题原貌。
@MainActor
private struct MeOfflineStatusRow: View {
    let title: String
    let symbol: String
    @ObservedObject var reviewQueue: OfflineReviewQueueStore

    var body: some View {
        SpeakerGroupRow(
            title: title,
            subtitle: reviewQueue.pendingCount > 0 ? "待同步 \(reviewQueue.pendingCount) 条评分" : nil,
            symbol: symbol
        )
    }
}

/// 底部信息说明弹层：对应原型中“离线内容”与“导入提示”的底部弹窗交互。
private struct MeNoticeSheet: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let notice: AppNavigationNotice
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
            HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
                Image(systemName: notice.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.accentText.color)
                    .frame(width: 40, height: 40)
                    .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                    .accessibilityHidden(true)

                Text(notice.title)
                    .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
                    .foregroundStyle(palette.textPrimary.color)

                Spacer(minLength: Tokens.Spacing.xs)

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.textSecondary.color)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }

            Text(notice.message)
                .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                .foregroundStyle(palette.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            Button {
                dismiss()
            } label: {
                Text("知道了")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .accessibilityIdentifier("me.notice.confirm")
        }
        .padding(Tokens.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background.color)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("me.notice.\(notice.id)")
    }
}

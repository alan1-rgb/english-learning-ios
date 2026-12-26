import SwiftUI

/// 「我的课程」Tab 与课程目录共用的值类型导航路由：
/// 将原本散落在多处的无 `value` `NavigationLink` 全部收敛到 `NavigationStack(path:)` 管控下，
/// 点击底部「课文」Tab 或首页「查看全部」时只需清空 `NavigationPath` 即可稳定回到「我的课程」根页，
/// 不再依赖 `.id(UUID)` 销毁重建 `NavigationStack`。
enum LessonsRoute: Hashable {
    case course(LessonCourse)
    case lesson(lessonId: String, courseId: String, courseTitle: String)
}

/// 「我的课程」页面（对齐原型 `courses` 布局，保留超三门课程的游标分页、跨页搜索与三档筛选策略）。
/// - 顶栏：系统大标题「我的课程」+ 右上角搜索按钮与「学习历史」时钟入口。
/// - 主内容：默认收起搜索栏与分段器，首屏依次呈现「继续学习」卡（有本机历史时）、「全部课程」分区头与独立圆角课程卡片。
/// - 搜索态：点放大镜展开搜索框与三档分段筛选，输入关键词后无缝切换至跨页全目录搜索结果。
@MainActor
struct LessonsView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @StateObject private var model: CursorListModel<LessonCourse>
    @StateObject private var search: LessonCatalogSearchModel
    /// 复用首页的最近课文预览模型，获取服务端真实阅读进度百分比与课次，不改任何后端接口。
    @StateObject private var resumeModel: HomeLessonModel
    @ObservedObject var history: LessonHistoryStore
    /// 当调用方（如 `HubDestinationSheet`）未注入外部 `navigationPath` 时回退使用的本机路径状态。
    @State private var localPath = NavigationPath()
    @State private var query = ""
    @State private var showsSearch = false
    @State private var filter: LessonRecordFilter = .all
    /// 监听本机历史变化时单独维护刷新任务，离页时及时取消避免悬空任务。
    @State private var resumeTask: Task<Void, Never>?

    private let service: LessonsService
    /// 以下导航依赖均带默认 nil，保持 LearningHubView 等既有调用点零改动兼容；
    /// 根标签栏 RootTabView 会注入完整依赖以打通右上角「学习历史」及其二级页面。
    private let navigationClient: APIClient?
    private let showAllCourses: (() -> Void)?
    private let showChatHistory: (() -> Void)?
    private let showStudy: (() -> Void)?
    private let today: TodayModel?
    /// 可选外部注入的 `NavigationPath` 绑定：由 `RootTabNavigationState` 持有以在不重建栈的前提下清空二级页面。
    private let externalNavigationPath: Binding<NavigationPath>?
    /// 外部根页重置递增信号：变化时收起搜索栏、清空关键词并取消搜索任务，但保留已加载的课程列表缓存。
    private let resetSignal: Int
    /// 可选回调：向根导航状态机上报当前搜索态是否激活，用于判断回到根页时是否需要触发重置信号。
    private let onSearchStateChange: ((Bool) -> Void)?
    /// 可选离线缓存仓库：供课程栈内推入 `AppDestinationView` 时透传，不触发任何业务写入。
    private let offlineCache: OfflineCacheStore?

    init(
        service: LessonsService,
        history: LessonHistoryStore,
        navigationClient: APIClient? = nil,
        showAllCourses: (() -> Void)? = nil,
        showChatHistory: (() -> Void)? = nil,
        showStudy: (() -> Void)? = nil,
        today: TodayModel? = nil,
        navigationPath: Binding<NavigationPath>? = nil,
        resetSignal: Int = 0,
        onSearchStateChange: ((Bool) -> Void)? = nil,
        offlineCache: OfflineCacheStore? = nil
    ) {
        self.service = service
        self.history = history
        self.navigationClient = navigationClient
        self.showAllCourses = showAllCourses
        self.showChatHistory = showChatHistory
        self.showStudy = showStudy
        self.today = today
        self.externalNavigationPath = navigationPath
        self.resetSignal = resetSignal
        self.onSearchStateChange = onSearchStateChange
        self.offlineCache = offlineCache
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程加载失败，请重试。", fetch: service.courses
        ))
        _search = StateObject(wrappedValue: LessonCatalogSearchModel(
            fetchCourses: service.courses, fetchLessons: { try await service.lessons(courseId: $0, afterId: $1) }
        ))
        _resumeModel = StateObject(wrappedValue: HomeLessonModel(service: service))
    }

    /// 优先使用根 Tab 注入的外部 `NavigationPath`，未注入时自动回退到本地 `@State`，兼容弹层等独立入口。
    private var pathBinding: Binding<NavigationPath> {
        externalNavigationPath ?? $localPath
    }

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var isSearchActive: Bool { showsSearch || hasQuery }

    /// 结合本机最近打开历史、已加载课程列表和服务端详情快照生成「继续学习」卡展示数据。
    /// 没有本机历史时返回 nil，不在界面上编造假数据。
    private var resumeSummary: LessonResumeSummary? {
        LessonResumeSummary(
            history: history.entries,
            courses: model.items,
            loadedDetail: resumeModel.detail,
            loadedCourseTitle: resumeModel.courseTitle,
            loadedLessonNumber: resumeModel.lessonNumber,
            loadedPercent: resumeModel.percent
        )
    }

    var body: some View {
        NavigationStack(path: pathBinding) {
            Group {
                if hasQuery {
                    CatalogSearchResultsView(
                        model: search,
                        query: query,
                        filter: filter,
                        service: service,
                        history: history
                    )
                } else {
                    let filteredCourses = LessonCatalogFilter.courses(
                        model.items,
                        query: "",
                        filter: filter,
                        history: history.entries
                    )
                    CatalogContentScrollView(
                        model: model,
                        items: filteredCourses,
                        searchKey: filter.rawValue,
                        isFiltering: filter != .all,
                        loadingText: "正在读取课程…",
                        emptySymbol: "books.vertical",
                        emptyTitle: filter == .all ? "暂无课程" : "没有匹配课程",
                        emptyText: filter == .all
                            ? "当前还没有可学习的课程，可稍后下拉刷新查看。"
                            : "当前筛选条件下暂无课程，可切换为「全部」查看。",
                        resetFilter: filter == .all ? nil : { filter = .all },
                        beforeRefresh: { await flushCatalogProgress(service: service, history: history) },
                        afterRefresh: { await resumeModel.refresh(history.entries.first, courses: model.items) }
                    ) {
                        // 有本机学习历史时，首屏第一项呈现原型「继续学习」卡，通过值类型 LessonsRoute 推入最近课文阅读页。
                        if let summary = resumeSummary {
                            NavigationLink(
                                value: LessonsRoute.lesson(
                                    lessonId: summary.lessonId,
                                    courseId: summary.courseId,
                                    courseTitle: summary.navigationCourseTitle
                                )
                            ) {
                                LessonResumeCard(summary: summary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("catalog.resumeLesson")
                        }

                        // 「全部课程」分区头；未展开搜索时把三档筛选收纳在右侧轻量菜单，避免常驻分段条挤占首屏。
                        CatalogSectionHeader(
                            title: "全部课程",
                            filter: $filter,
                            showsFilterMenu: !showsSearch
                        )
                    } content: { courses in
                        // 每门课程独立成一张 Speaker 圆角灰卡，卡片之间保持原型 14pt 垂直间距。
                        LazyVStack(alignment: .leading, spacing: Tokens.CompactList.groupSpacing) {
                            ForEach(courses) { course in
                                NavigationLink(value: LessonsRoute.course(course)) {
                                    LessonCatalogCourseRow(course: course)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("catalog.course.\(course.id)")
                            }
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                // 仅在点击右上角放大镜后展示搜索框与三档分段筛选，默认首屏干净对齐原型。
                if showsSearch {
                    CatalogSearchControls(
                        query: $query,
                        filter: $filter,
                        showsSearch: $showsSearch,
                        prompt: "搜索课程名或课文名"
                    )
                }
            }
            .appPageCanvas(grouped: true)
            .foregroundStyle(palette.textPrimary.color)
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .navigationTitle("我的课程")
            .navigationBarTitleDisplayMode(.large)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showsSearch = true } label: {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索课程和课文")
                    .accessibilityIdentifier("catalog.search.open")

                    // 对齐原型右上角「学习历史」时钟入口；仅在注入会话客户端时展示，点击推入 LearningHistoryView。
                    if navigationClient != nil {
                        NavigationLink(value: AppRoute.learningHistory) {
                            Image(systemName: "clock")
                        }
                        .accessibilityLabel("学习历史")
                        .accessibilityIdentifier("catalog.history.open")
                    }
                }
            }
            .tint(palette.accentText.color)
            // 统一承接课程目录页与课文阅读页两类值路由，确保清空 path 后可无残留退回「我的课程」根页。
            .navigationDestination(for: LessonsRoute.self) { route in
                switch route {
                case .course(let course):
                    CourseLessonsView(course: course, service: service, history: history)
                case let .lesson(lessonId, courseId, courseTitle):
                    LessonView(
                        lessonId: lessonId,
                        courseId: courseId,
                        courseTitle: courseTitle,
                        service: service
                    )
                }
            }
            // 统一承接课文阅读页推出的听写、设置与查词详情值路由，避免子视图再叠加布尔 navigationDestination。
            .navigationDestination(for: LessonReaderDestination.self) { destination in
                LessonReaderDestinationView(destination: destination, service: service)
            }
            .navigationDestination(for: AppRoute.self) { route in
                if let navigationClient {
                    AppDestinationView(
                        route: route,
                        client: navigationClient,
                        lessonsService: service,
                        history: history,
                        showAllCourses: showAllCourses ?? {},
                        showChatHistory: showChatHistory ?? {},
                        showStudy: showStudy,
                        today: today,
                        offlineCache: offlineCache
                    )
                    .toolbar(.visible, for: .navigationBar)
                }
            }
            .onChange(of: hasQuery) { active in
                // 用户清空或取消时彻底清除搜索缓存；仅导航进详情时才保留行，维持 NavigationLink 稳定。
                if !active { search.cancel() }
            }
            .onChange(of: isSearchActive) { active in
                onSearchStateChange?(active)
            }
            .onChange(of: resetSignal) { _ in
                // 收到根 Tab 重置信号时收起搜索栏、清空关键词并取消进行中的搜索任务，
                // 但保留已加载的课程列表缓存 `model`，避免切换 Tab 出现整页闪烁或重复拉取接口。
                if showsSearch { showsSearch = false }
                if !query.isEmpty { query = "" }
                search.cancel()
                onSearchStateChange?(false)
            }
            .onChange(of: history.entries.first) { latest in
                // 当用户在其他入口（如首页/学习历史）打开了新课文时，即时同步继续学习卡的真实进度。
                resumeTask?.cancel()
                resumeTask = Task {
                    await resumeModel.refresh(latest, courses: model.items)
                }
            }
            .onDisappear {
                resumeTask?.cancel()
            }
        }
        // 将当前 NavigationStack 的值类型推栈动作注入环境，供任意层级的 LessonView 统一压入听写/设置/查词详情。
        .environment(\.pushLessonReaderDestination) { destination in
            pathBinding.wrappedValue.append(destination)
        }
    }
}

/// 「课程目录」页面（对齐原型 `catalog` 布局，首页课程卡和课文 Tab 共用同一个目录页）。
/// - 导航栏：显示当前课程名称 + 右上角搜索放大镜按钮。
/// - 主内容：顶部 155pt 主题封面横幅 + 真实课时统计/简介 + 「课程目录」分区头（右侧筛选菜单）+ 单张圆角分组课文卡。
/// - 返回或下拉刷新时始终重新排空保存队列并向服务器刷新完成数。
@MainActor
struct CourseLessonsView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let course: LessonCourse
    let service: LessonsService
    @ObservedObject var history: LessonHistoryStore
    @StateObject private var model: CursorListModel<LessonSummary>
    @StateObject private var coursePages: CursorListModel<LessonCourse>
    @State private var query = ""
    @State private var showsSearch = false
    @State private var filter: LessonRecordFilter = .all

    /// 保留 `showsCourseTitle` 参数兼容首页调用；按 P8 原型要求默认以课程名作为导航栏标题。
    private let showsCourseTitle: Bool

    init(
        course: LessonCourse,
        service: LessonsService,
        history: LessonHistoryStore,
        showsCourseTitle: Bool = true
    ) {
        self.showsCourseTitle = showsCourseTitle
        self.course = course
        self.service = service
        self.history = history
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课文目录加载失败，请重试。",
            fetch: { try await service.lessons(courseId: course.id, afterId: $0) }
        ))
        _coursePages = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程完成数更新失败，请下拉重试。", fetch: service.courses
        ))
    }

    private var currentCourse: LessonCourse { coursePages.items.first { $0.id == course.id } ?? course }
    private var hasFilterOrQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || filter != .all }

    var body: some View {
        let filteredLessons = LessonCatalogFilter.lessons(
            model.items,
            courseTitle: currentCourse.title,
            query: query,
            filter: filter,
            history: history.entries
        )

        CatalogContentScrollView(
            model: model,
            items: filteredLessons,
            searchKey: query + filter.rawValue,
            isFiltering: hasFilterOrQuery,
            loadingText: "正在读取课文目录…",
            emptySymbol: "doc.text",
            emptyTitle: hasFilterOrQuery ? "没有匹配课文" : "暂无课文",
            emptyText: hasFilterOrQuery
                ? "当前搜索或筛选条件下暂无课文，可重置条件后查看全部。"
                : "这门课程下暂时还没有课文。",
            resetFilter: hasFilterOrQuery ? {
                query = ""
                filter = .all
            } : nil,
            beforeRefresh: refreshCourse
        ) {
            // 顶部 155pt 主题封面横幅：与课程卡片同源，使用纯 Speaker 蓝白灰动态配色。
            LessonCourseArtwork(courseId: currentCourse.id, kind: .banner)

            // 封面下方保留真实完成统计、可选课程简介与完成数更新失败提示；
            // 不叠在插画上，保证在深浅模式与辅助大字号下文字始终清晰且完整换行。
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(LessonCatalogCourseSubtitle.statsText(for: currentCourse))
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .foregroundStyle(palette.textSecondary.color)
                    if currentCourse.isCompleted {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.success.color)
                            .accessibilityLabel("课程已完成")
                    }
                }
                if let description = LessonCatalogCourseSubtitle.trimmedDescription(for: currentCourse) {
                    Text(description)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .foregroundStyle(palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let message = coursePages.errorMessage {
                    Text(message)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.error.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 0)
            .padding(.top, 10)

            // 「课程目录」分区头：按原型位于封面下方，右侧承载默认态的三档筛选菜单。
            CatalogSectionHeader(
                title: "课程目录",
                filter: $filter,
                showsFilterMenu: !showsSearch
            )
        } content: { lessons in
            // 课文列表采用单张 Speaker 圆角灰卡包裹，行间用 1pt 左缩进分隔线隔开（对齐原型 .card.group）。
            VStack(spacing: 0) {
                ForEach(Array(lessons.enumerated()), id: \.element.id) { index, lesson in
                    // 搜索与目录都通过值类型 LessonsRoute 推入 LessonView，确保受外层 NavigationPath 统一管控。
                    NavigationLink(
                        value: LessonsRoute.lesson(
                            lessonId: lesson.id,
                            courseId: course.id,
                            courseTitle: currentCourse.title
                        )
                    ) {
                        LessonCatalogLessonRow(
                            lesson: lesson,
                            number: (model.items.firstIndex { $0.id == lesson.id } ?? index) + 1,
                            history: history.entries
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("catalog.lesson.\(lesson.id)")

                    if index < lessons.count - 1 {
                        CatalogGroupDivider()
                    }
                }
            }
            .background(
                palette.card.color,
                in: RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius, style: .continuous)
            )
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if showsSearch {
                CatalogSearchControls(
                    query: $query,
                    filter: $filter,
                    showsSearch: $showsSearch,
                    prompt: "搜索课文名"
                )
            }
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle(showsCourseTitle ? currentCourse.title : "课程目录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showsSearch = true } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索课文")
                .accessibilityIdentifier("catalog.course.search.open")
            }
        }
        .tint(palette.accentText.color)
        // 多页目录滑到底部全部拉完时同步写入会话缓存，供进入课文详情页时零网络复用相邻课列表。
        .onChange(of: model.nextAfterId) { nextAfterId in
            if model.hasLoaded, nextAfterId == nil, model.errorMessage == nil {
                service.cacheCompleteCourseDirectory(courseId: course.id, lessons: model.items)
            }
        }
        .onChange(of: model.items.count) { _ in
            if model.hasLoaded, model.nextAfterId == nil, model.errorMessage == nil {
                service.cacheCompleteCourseDirectory(courseId: course.id, lessons: model.items)
            }
        }
    }

    private func refreshCourse() async {
        await flushCatalogProgress(service: service, history: history)
        guard !Task.isCancelled else { return }
        // 复用已有 courses 接口和分页器；目标课程可能在后页，不能只检查第一页。
        await coursePages.refresh()
        while !Task.isCancelled, coursePages.errorMessage == nil,
              !coursePages.items.contains(where: { $0.id == course.id }), let cursor = coursePages.nextAfterId {
            await coursePages.loadMore()
            if coursePages.nextAfterId == cursor { break }
        }
    }
}

/// 返回目录前排空同一 service 的保存队列，避免 GET 抢在离开课文时的 PUT 前面读到旧完成数。
@MainActor
private func flushCatalogProgress(service: LessonsService, history: LessonHistoryStore) async {
    for entry in history.entries {
        guard !Task.isCancelled else { return }
        await service.progressSaver(lessonId: entry.id).flush()
    }
}

/// 分区标题栏（最小高度 45pt、顶部留白 9pt）；外层 gutter 由课程列表统一提供 12pt。
/// 当未展开顶部搜索框时，右侧提供轻量三档记录筛选菜单，既保留超三门筛选策略又不挤占首屏空间。
struct CatalogSectionHeader: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    @Binding var filter: LessonRecordFilter
    let showsFilterMenu: Bool

    var body: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Text(title)
                .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .uiLayoutProbe("catalog.section.title")
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: Tokens.Spacing.xs)

            if showsFilterMenu {
                Menu {
                    ForEach(LessonRecordFilter.allCases) { option in
                        Button {
                            filter = option
                        } label: {
                            if filter == option {
                                Label(option.title, systemImage: "checkmark")
                            } else {
                                Text(option.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: Tokens.Spacing.xxs) {
                        Text(filter.title)
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .medium)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(palette.accentText.color)
                    .padding(.horizontal, filter == .all ? Tokens.Spacing.xs : Tokens.Spacing.sm)
                    .padding(.vertical, 6)
                    .background {
                        if filter != .all {
                            // 启用筛选时用 Speaker 浅蓝胶囊提示当前并非「全部」视图，避免用户误以为丢课。
                            Capsule().fill(palette.surfaceBlue.color)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("记录筛选，当前：\(filter.title)")
                .accessibilityIdentifier("catalog.filter")
            }
        }
        .frame(minHeight: 45)
        .padding(.horizontal, 0)
        .padding(.top, 9)
    }
}

/// 单张圆角分组卡片内的行间 1pt 细分隔线，左侧缩进对齐课文标题起始位置（14pt 内边距 + 40pt 图标块 + 12pt 间距）。
private struct CatalogGroupDivider: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    var body: some View {
        Rectangle()
            .fill(palette.border.color)
            .frame(height: 1)
            .padding(.leading, Tokens.CompactList.rowPadding + 40 + Tokens.Spacing.sm)
    }
}

/// 展开搜索时挂载在页面顶部的输入栏与三档筛选条。
/// 复用全站统一的 `SpeakerSegmentedControl` 与 `speakerInputStyle`，关闭后彻底撤出首屏布局。
private struct CatalogSearchControls: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @Binding var query: String
    @Binding var filter: LessonRecordFilter
    @Binding var showsSearch: Bool
    let prompt: String
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            HStack(alignment: .bottom, spacing: Tokens.Spacing.xs) {
                TextField(prompt, text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .speakerInputStyle(label: prompt)
                    .focused($searchFocused)
                    .accessibilityIdentifier("catalog.search")

                Button("取消") {
                    // 收起与清空一起执行；空查询会移除搜索视图，并取消它持有的分页任务。
                    query = ""
                    showsSearch = false
                    searchFocused = false
                }
                .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .medium)
                .foregroundStyle(palette.accentText.color)
                .frame(minHeight: 44)
                .fixedSize()
                .accessibilityIdentifier("catalog.search.cancel")
            }
            .onAppear { searchFocused = true }

            SpeakerSegmentedControl(
                options: LessonRecordFilter.allCases,
                selection: $filter,
                title: \.title,
                identifierPrefix: "catalog.filter",
                accessibilityLabelText: "记录筛选"
            )
            .accessibilityIdentifier("catalog.filter")
        }
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.vertical, Tokens.Spacing.xs)
        .background(palette.background.color)
        .overlay(alignment: .bottom) {
            AppHairline()
        }
    }
}

/// 跨页全局搜索结果视图：保留完整搜索遍历、增量渲染、失败显式重试与下拉刷新逻辑，
/// 样式同步为「课程」独立圆角卡片分区与「课文」单张圆角分组卡片。
@MainActor
private struct CatalogSearchResultsView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: LessonCatalogSearchModel
    let query: String
    let filter: LessonRecordFilter
    let service: LessonsService
    @ObservedObject var history: LessonHistoryStore

    var body: some View {
        let courses = LessonCatalogFilter.courses(model.courses, query: query, filter: filter, history: history.entries)
        let results = model.matchingResults(query: query, filter: filter, history: history.entries)
        let hasAnyMatch = !courses.isEmpty || !results.isEmpty

        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !courses.isEmpty {
                    searchSectionTitle("课程")
                    LazyVStack(alignment: .leading, spacing: Tokens.CompactList.groupSpacing) {
                        ForEach(courses) { course in
                            NavigationLink(value: LessonsRoute.course(course)) {
                                LessonCatalogCourseRow(course: course)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !results.isEmpty {
                    searchSectionTitle("课文")
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, result in
                            NavigationLink(
                                value: LessonsRoute.lesson(
                                    lessonId: result.lesson.id,
                                    courseId: result.course.id,
                                    courseTitle: result.course.title
                                )
                            ) {
                                LessonCatalogLessonRow(
                                    lesson: result.lesson,
                                    number: result.number,
                                    courseTitle: result.course.title,
                                    history: history.entries
                                )
                            }
                            .buttonStyle(.plain)

                            if index < results.count - 1 {
                                CatalogGroupDivider()
                            }
                        }
                    }
                    .background(
                        palette.card.color,
                        in: RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius, style: .continuous)
                    )
                }

                if let message = model.errorMessage {
                    // 已有部分搜索结果时使用紧凑错误态，空白时使用标准 230pt 错误卡片。
                    AppStateView.error(
                        title: "搜索暂时失败",
                        message: message,
                        actionTitle: "重试搜索",
                        isRetrying: model.isLoading,
                        inCard: true,
                        compact: hasAnyMatch
                    ) {
                        model.retry()
                    }
                    .padding(.top, hasAnyMatch ? 14 : Tokens.Spacing.xs)
                } else if model.isLoading || !model.isComplete {
                    AppStateView.loading(
                        message: "正在搜索全部课程与课文…",
                        inCard: true,
                        compact: hasAnyMatch
                    )
                    .padding(.top, hasAnyMatch ? 14 : Tokens.Spacing.xs)
                } else if !hasAnyMatch {
                    AppStateView.empty(
                        symbol: "magnifyingglass",
                        title: "没有匹配结果",
                        message: "没有匹配的课程或课文，可尝试换个关键词或调整筛选。",
                        inCard: true
                    )
                    .padding(.top, Tokens.Spacing.xs)
                }
            }
            .padding(.horizontal, Tokens.CompactList.pageGutter)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, 14)
        }
        .background(palette.background.color)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .task { await refresh() }
        .refreshable { await refresh(); await model.waitForCurrentLoad() }
        .onDisappear { model.cancel(clearResults: false) }
    }

    private func searchSectionTitle(_ title: String) -> some View {
        Text(title)
            .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .bold)
            .foregroundStyle(palette.textPrimary.color)
            .frame(minHeight: 45, alignment: .leading)
            .padding(.horizontal, 2)
            .padding(.top, 9)
            .accessibilityAddTraits(.isHeader)
    }

    private func refresh() async {
        await flushCatalogProgress(service: service, history: history)
        guard !Task.isCancelled else { return }
        model.start()
    }
}

/// 课程页与目录页共用的滚动列表容器：
/// 保留游标分页、筛选自动拉满全部页、下拉刷新与任务代次取消逻辑，
/// 并将旧的 insetGrouped List 升级为符合原型的 ScrollView 卡片流 + 通用 AppStateView 状态卡。
@MainActor
private struct CatalogContentScrollView<Item: Decodable & Identifiable, Header: View, ItemsContent: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: CursorListModel<Item>
    let items: [Item]
    let searchKey: String
    let isFiltering: Bool
    let loadingText: String
    let emptySymbol: String
    let emptyTitle: String
    let emptyText: String
    var resetFilter: (() -> Void)? = nil
    let beforeRefresh: () async -> Void
    var afterRefresh: () async -> Void = {}
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: ([Item]) -> ItemsContent
    @State private var actionTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header()

                if !items.isEmpty {
                    content(items)
                }

                // 底部状态区：无数据时使用标准 230pt 居中状态卡，已有数据时切换紧凑态或显示「加载更多」次按钮。
                if let message = model.errorMessage {
                    AppStateView.error(
                        title: "暂时无法加载",
                        message: message,
                        actionTitle: "重试加载",
                        isRetrying: model.isLoading,
                        inCard: true,
                        compact: !items.isEmpty
                    ) {
                        actionTask?.cancel()
                        actionTask = Task {
                            await model.retry()
                            if isFiltering { await model.loadRemainingPages() }
                        }
                    }
                    .padding(.top, items.isEmpty ? Tokens.Spacing.xs : 14)
                } else if !model.hasLoaded || model.isLoading {
                    AppStateView.loading(
                        message: loadingText,
                        inCard: true,
                        compact: !items.isEmpty
                    )
                    .padding(.top, items.isEmpty ? Tokens.Spacing.xs : 14)
                } else if model.nextAfterId != nil {
                    // 课程或课文超出一页时，提供显式的「加载更多」次按钮，保留原有手动分页策略。
                    Button("加载更多") {
                        actionTask?.cancel()
                        actionTask = Task { await model.loadMore() }
                    }
                    .buttonStyle(.appSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 14)
                    .accessibilityIdentifier("catalog.loadMore")
                } else if items.isEmpty {
                    AppStateView.empty(
                        symbol: emptySymbol,
                        title: emptyTitle,
                        message: emptyText,
                        actionTitle: resetFilter != nil ? "查看全部" : nil,
                        inCard: true,
                        action: resetFilter
                    )
                    .padding(.top, Tokens.Spacing.xs)
                }
            }
            .padding(.horizontal, Tokens.CompactList.pageGutter)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(palette.background.color)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        // task 随页面消失或筛选条件改变而取消；刷新代次由 CursorListModel 隔离旧响应。
        .task(id: searchKey) { await refresh() }
        .refreshable { await refresh() }
        .onDisappear { actionTask?.cancel() }
    }

    private func refresh() async {
        actionTask?.cancel()
        await beforeRefresh()
        guard !Task.isCancelled else { return }
        await model.refresh()
        if isFiltering { await model.loadRemainingPages() }
        guard !Task.isCancelled else { return }
        await afterRefresh()
    }
}

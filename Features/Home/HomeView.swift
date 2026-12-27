import SwiftUI

/// 页面由首页栈承载，底栏高亮取决于当前目的页。例如学习历史高亮“我的”，返回仍回到练习中心。
enum HomePage: Hashable {
    case practice, app(AppRoute), catalog(String), speaking, grammar, matching, chat(String?)
    case reader(id: String, course: String, title: String, blind: Bool)
    case dictation(String)

    var tab: AppTab {
        switch self {
        case .practice, .grammar, .matching: return .home
        case .app(.dictionary), .app(.notebook): return .study
        case .app: return .me
        case .catalog, .reader, .dictation: return .lessons
        case .speaking, .chat: return .chat
        }
    }
}

@MainActor
struct HomeView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: TodayModel
    @ObservedObject var history: LessonHistoryStore
    /// 集中管理首页导航路径、强类型镜像栈、底栏高亮与 NavigationStack 身份标识。
    @ObservedObject var navigation: HomeNavigationState
    @StateObject private var courses: CursorListModel<LessonCourse>
    @StateObject private var preview: HomeLessonModel
    @StateObject private var dictation = PracticeDictationSession()
    let service: LessonsService
    let study: StudyModel
    let chat: ChatListModel
    let navigationClient: APIClient
    let showAllCourses: () -> Void
    let showChatHistory: () -> Void
    let startStudy: () -> Void
    /// 可选传入当前账号离线缓存仓库，供首页导航栈推入 `.offlineStatus` 时复用同一份隔离存储。
    let offlineCache: OfflineCacheStore?

    init(model: TodayModel, service: LessonsService, history: LessonHistoryStore, study: StudyModel,
         chat: ChatListModel, navigationClient: APIClient, navigation: HomeNavigationState,
         showAllCourses: @escaping () -> Void, showChatHistory: @escaping () -> Void, startStudy: @escaping () -> Void,
         offlineCache: OfflineCacheStore? = nil) {
        self.model = model
        self.service = service
        self.history = history
        self.study = study
        self.chat = chat
        self.navigationClient = navigationClient
        self.navigation = navigation
        self.showAllCourses = showAllCourses
        self.showChatHistory = showChatHistory
        self.startStudy = startStudy
        self.offlineCache = offlineCache
        _preview = StateObject(wrappedValue: HomeLessonModel(service: service))
        _courses = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程加载失败，请重试。", fetch: service.courses
        ))
    }

    var body: some View {
        // 先用局部变量快照本次渲染对应的纯逻辑代次 `navigationGeneration`，
        // 让内部 `.onAppear` 闭包捕获“它被渲染时的代次”而不是回调执行时的最新代次：
        // 这样点击底部“首页”Tab 触发 `resetToRoot()` 后，正在出栈的子页即便延迟触发 `onAppear`，
        // 状态机也能立即识别其代次已过期并忽略，不会把首页 `.home` 高亮覆写成旧子页的 Tab。
        let currentGeneration = navigation.navigationGeneration
        // 关键设计：
        // 保留外层 `ZStack` + 内部单一永久稳定的 `NavigationStack(path: $navigation.path)`，
        // 彻底移除 `.id(...)` 强制销毁重建——首页在整个登录会话内始终只有同一个底层 `UINavigationController`
        // 与 `UIKitNavigationBar`，重置回根页仅通过清空 `navigation.path` 完成，且完整保留三个 `@StateObject` 缓存。
        ZStack {
            NavigationStack(path: $navigation.path) {
                VStack(spacing: 0) {
                    header
                    LearningScroll {
                        search
                        summary
                        // 按既定空态取舍：没有阅读历史时整块不渲染，避免留下孤立的“继续学习”标题。
                        // 用户仍可通过“快捷练习 -> 全部 -> 学习历史”或“我的”Tab 查看历史记录。
                        // 首页包含多个固定模块，将分节标题顶距收紧为 3pt（默认 9pt 仍保留给练习中心等页面），
                        // 配合上方卡片紧缩共释放约 68pt，使「我的课程」首条课程完整呈现在首屏内。
                        if let recent = history.entries.first {
                            LearningSectionTitle(title: "继续学习", link: "学习历史", identifier: "home.history", topPadding: 3) {
                                open(.history)
                            }
                            resume(recent)
                        }
                        LearningSectionTitle(title: "快捷练习", link: "全部", identifier: "home.hub.practice", topPadding: 3) {
                            navigation.push(.practice)
                        }
                        PracticeEntryGrid(expanded: false, open: open)
                        LearningSectionTitle(title: "我的课程", link: "查看全部", identifier: "home.allCourses",
                                             topPadding: 3, action: showAllCourses)
                        courseList
                    }
                    .refreshable {
                        await model.refresh()
                        await model.refreshStreak()
                        await refreshCourses()
                    }
                }
                .buttonStyle(LearningPressStyle())
                .appPageCanvas(grouped: true)
                .foregroundStyle(palette.textPrimary.color)
                .toolbar(.hidden, for: .navigationBar)
                // 根页出现时带着所属逻辑代次快照上报：仅代次匹配且栈为空时将底栏高亮同步回 `.home`。
                .onAppear {
                    navigation.handleRootAppear(for: currentGeneration)
                }
                .navigationDestination(for: HomePage.self) { page in
                    // 目的页出现时校验逻辑代次与栈顶一致性，防止已出栈的旧子页延迟覆写底栏高亮。
                    destination(page).onAppear {
                        navigation.handleDestinationAppear(page, for: currentGeneration)
                    }
                }
                // 历史页内部的生词本和统计仍然使用 AppRoute，保留原来的二级导航能力。
                .navigationDestination(for: AppRoute.self) { route in
                    // 二级 AppRoute 目的页同样按逻辑代次与非空路径守卫，避免旧出栈页面污染首页底栏高亮。
                    appDestination(route).onAppear {
                        navigation.handleAppRouteAppear(route, for: currentGeneration)
                    }
                }
                // 首页“我的课程”进入 CourseLessonsView 后，课程目录中的课文行改用值类型 LessonsRoute，
                // 在首页导航栈同样注册该路由，确保从首页进入课程目录再打开课文完全受 navigation.path 管控。
                .navigationDestination(for: LessonsRoute.self) { route in
                    lessonsDestination(route).onAppear {
                        navigation.handleLessonsRouteAppear(for: currentGeneration)
                    }
                }
                // 统一承接从首页阅读页推出的听写、设置与查词详情值路由，避免子视图再叠加布尔 navigationDestination。
                .navigationDestination(for: LessonReaderDestination.self) { destination in
                    LessonReaderDestinationView(destination: destination, service: service)
                        .onAppear {
                            navigation.handleLessonReaderDestinationAppear(destination, for: currentGeneration)
                        }
                }
            }
            // 将首页导航栈的 LessonReaderDestination 推栈动作注入环境，供首页路径下的 LessonView 复用。
            .environment(\.pushLessonReaderDestination) { destination in
                navigation.pushLessonReaderDestination(destination)
            }
        }
        .tint(palette.accentText.color)
        // 首次加载任务挂在 NavigationStack 外层：清空 path 回首页根页时，
        // 不会重复触发全量接口刷新或导致课程列表闪烁；下拉刷新仍由内部 `.refreshable` 负责。
        .task { await model.refresh() }
        .task { await model.refreshStreak() }
        .task { await refreshCourses() }
        // 监听系统右滑返回或返回按钮引起的 path.count 变化，及时同步镜像栈与底栏高亮。
        .onChange(of: navigation.path.count) { count in
            navigation.syncPathCount(count)
        }
    }

    private var header: some View {
        HStack(spacing: 1) {
            // 按原型 .phone h1 规范略微收紧大标题字距（-0.8pt）。
            Text("今日").designFont(26.4, relativeTo: .title, weight: .bold)
                .tracking(-0.8)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let days = model.streakDays {
                HStack(spacing: 5) {
                    Image(systemName: "flame").font(.system(size: 16)).accessibilityHidden(true)
                    // 使用 designFont 关联系统 .caption 文字样式，让连续天数胶囊跟随系统动态字号缩放。
                    Text("连续 \(days) 天").designFont(12.8, relativeTo: .caption, weight: .semibold)
                }
                .foregroundStyle(palette.accentText.color)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(palette.surfaceBlue.color, in: Capsule())
                .accessibilityIdentifier("home.streak")
            }
            Button { navigation.push(.app(.settings)) } label: {
                Image(systemName: "gearshape").font(.system(size: 22))
                    .foregroundStyle(palette.accentText.color)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("偏好设置").accessibilityIdentifier("home.settings")
        }
        // 下方 LearningScroll 顶部已自带 8pt 占位留白，页头底部收紧到 2pt 避免双重留白，释放 8pt 首屏高度。
        .padding(.leading, 18).padding(.trailing, 10).padding(.top, 5).padding(.bottom, 2)
    }

    private var search: some View {
        let entry = AppNavigationEntry.homeDictionary
        return Button { navigation.push(.app(entry.route)) } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.symbol).font(.system(size: 20)).accessibilityHidden(true)
                Text("查单词、释义和发音").designFont(14.72, relativeTo: .body)
            }
            // 搜索占位图标与提示文案采用统一的次要文字色，避免比正文标题更重。
            .foregroundStyle(palette.textSecondary.color)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .glassContentBackground(.searchEntry)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("查词").accessibilityHint("打开词典，可查词或按标签浏览词库")
        .accessibilityIdentifier("home.dictionary")
    }

    @ViewBuilder private var summary: some View {
        if let queue = model.queue {
            TodayStudyCard(queue: queue, due: model.dueCountText, start: startStudy)
            if !queue.schedulingEnabled {
                Text("自动调度尚未开启，暂时无法评级。可先选词书、查词或查看计划。")
                    .padding(.top, Tokens.Spacing.xs)
            }
            if queue.items.isEmpty {
                Text("当前没有待学词。可以选择词书，或稍后回来复习。")
                    .padding(.top, Tokens.Spacing.xs)
            }
        } else if model.isLoading {
            AppStateView.loading(message: "正在读取今日计划…", compact: true)
                .glassStateCard()
                .padding(.top, Tokens.Spacing.xs)
        }
        if let message = model.errorMessage {
            AppStateView.error(
                title: "今日计划加载失败",
                message: message,
                actionTitle: "刷新队列",
                isRetrying: model.isLoading,
                compact: true
            ) {
                Task { await model.refresh() }
            }
            .glassStateCard()
            .accessibilityIdentifier("home.error")
            .padding(.top, Tokens.Spacing.xs)
        }
    }

    /// 本机有记录就保留入口，不能让统计或目录请求的失败挡住用户重读课文。
    private func resume(_ recent: LessonHistoryEntry) -> some View {
        let loaded = preview.detail?.id == recent.id
        let courseID = loaded ? preview.detail?.courseId ?? recent.courseId : recent.courseId
        let index = courses.items.firstIndex { $0.id == courseID }
        let title = index.map { courses.items[$0].title }
        return ResumeLessonCard(title: loaded ? preview.detail?.title ?? recent.title : recent.title,
                                courseTitle: loaded ? preview.courseTitle : title,
                                number: loaded ? preview.lessonNumber : nil,
                                percent: loaded ? preview.percent : nil, scene: index ?? 0) { open(.reading) }
    }

    @ViewBuilder private var courseList: some View {
        // 仅在真正有课程数据时渲染分组卡片外壳，避免加载中或空态出现多余的空圆角底框。
        if !courses.items.isEmpty {
            LearningGroup(items: Array(courses.items.prefix(3))) { course in
                Button { navigation.push(.catalog(course.id)) } label: {
                    LearningRow(symbol: "book", title: course.title,
                                subtitle: "共 \(course.lessonCount) 课 · 已完成 \(course.completedCount) 课")
                }
                // 使用 uiLayoutMeasured 同时保留原无障碍 ID 并在 Debug 测试中提供真实布局坐标锚点。
                .uiLayoutMeasured("home.course.\(course.id)")
            }
        }
        if let message = courses.errorMessage {
            AppStateView.error(
                title: "课程加载失败",
                message: message,
                actionTitle: "重试加载课程",
                isRetrying: courses.isLoading,
                compact: true
            ) {
                Task { await refreshCourses(retry: true) }
            }
            .glassStateCard()
            .padding(.top, Tokens.Spacing.xs)
        } else if courses.isLoading || !courses.hasLoaded {
            AppStateView.loading(message: "正在读取课程…", compact: true)
                .glassStateCard()
                .padding(.top, Tokens.Spacing.xs)
        } else if courses.items.isEmpty {
            AppStateView.empty(
                symbol: "books.vertical",
                title: "暂无课程",
                message: "当前还没有可学习的课程。",
                compact: true
            )
            .glassStateCard()
            .padding(.top, Tokens.Spacing.xs)
        }
    }

    private func refreshCourses(retry: Bool = false) async {
        // 等阅读器尚未完成的保存落地，再读取首页完成数。刷新课程不会改动闪卡学习队列。
        if let entry = history.entries.first { await service.progressSaver(lessonId: entry.id).flush() }
        guard !Task.isCancelled else { return }
        if retry { await courses.retry() } else { await courses.refresh() }
        await courses.loadRemainingPages(untilCount: 3)
        await preview.refresh(history.entries.first, courses: courses.items)
    }

    private func open(_ route: HubRoute) {
        // 点击时实时读取最近历史，并通过与测试共用的 `HomeRouteResolver` 解析动作：
        // 1. 有本机历史点击阅读/听力：推入首页导航栈并先重置听写草稿；
        // 2. 无本机历史点击阅读/听力/听写：走 `showAllCourses()` 切去「课文」Tab；
        // 3. 所有首页栈推入统一经由 `HomeNavigationState.push`，自带栈顶去重、防重入与脱敏面包屑。
        let action = HomeRouteResolver.resolve(
            route: route,
            recentHistory: history.entries.first,
            loadedDetail: preview.detail,
            loadedCourseTitle: preview.courseTitle,
            courses: courses.items,
            currentConversationID: chat.currentConversationID
        )
        switch action {
        case .push(let page, let resetsDictationDraft):
            guard navigation.canPush(page) else { return }
            if resetsDictationDraft {
                dictation.resetDraftForReading()
            }
            navigation.push(page)
        case .showAllCourses:
            showAllCourses()
        case .unsupported:
            assertionFailure("单词工具应由单词中心打开")
        }
    }

    private func appDestination(_ route: AppRoute) -> some View {
        // 首页与练习中心均隐藏了系统导航栏；推入依赖系统返回栏的目标页时必须显式恢复 .visible，
        // 避免 iOS 16-18 上导航栏隐藏状态向下泄漏导致返回按钮消失。
        AppDestinationView(route: route, client: navigationClient, lessonsService: service,
                           history: history, showAllCourses: showAllCourses, showChatHistory: showChatHistory,
                           offlineCache: offlineCache)
            .toolbar(.visible, for: .navigationBar)
    }

    /// 承载首页课程目录中推入的课程页或课文阅读页，保持与课文 Tab 完全一致的目标页构造方式。
    @ViewBuilder
    private func lessonsDestination(_ route: LessonsRoute) -> some View {
        switch route {
        case .course(let course):
            CourseLessonsView(course: course, service: service, history: history, showsCourseTitle: true)
                .toolbar(.visible, for: .navigationBar)
        case let .lesson(lessonId, courseId, courseTitle):
            LessonView(
                lessonId: lessonId,
                courseId: courseId,
                courseTitle: courseTitle,
                service: service
            )
        }
    }

    @ViewBuilder private func destination(_ page: HomePage) -> some View {
        switch page {
        // 练习中心与阅读器自带自定义页头，保持各自内部的导航栏隐藏声明，不强制显示系统栏。
        case .practice: PracticeCenterView(open: open)
        case .app(.settings):
            SettingsView(service: model.settingsService, title: "偏好设置")
                .toolbar(.visible, for: .navigationBar)
        case .app(let route): appDestination(route)
        case .catalog(let id):
            if let course = courses.items.first(where: { $0.id == id }) {
                CourseLessonsView(course: course, service: service, history: history, showsCourseTitle: true)
                    .toolbar(.visible, for: .navigationBar)
            } else {
                // 课程列表尚未就绪或已变更时提供稳定兜底视图并保持系统返回栏可见，避免空分支破坏导航栏状态一致性。
                AppStateView.empty(
                    symbol: "book",
                    title: "课程暂不可用",
                    message: "请返回首页刷新课程列表后重试。"
                )
                .glassStateCard()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background.color)
                .toolbar(.visible, for: .navigationBar)
            }
        case let .reader(id, course, title, blind):
            LessonView(lessonId: id, courseId: course, courseTitle: title, service: service, initialBlindMode: blind)
        case .dictation(let id):
            PracticeDictationView(id: id, service: service, session: dictation)
                .modifier(LessonHidesRootTabBar())
        case .speaking:
            SpeakingTasksView(service: study.speakingTasksService)
                .toolbar(.visible, for: .navigationBar)
        case .grammar:
            GrammarView(service: study.grammarService)
                .toolbar(.visible, for: .navigationBar)
        case .matching:
            MatchingView(service: study.matchingService)
                .toolbar(.visible, for: .navigationBar)
        case .chat(let id):
            // 聊天页在 fromPractice 模式下已按是否处于具体会话分别声明导航栏显隐
            //（会话详情自带自定义页头隐藏系统栏，会话列表显示系统栏），此处不叠加冲突的 .toolbar(.visible)。
            ChatView(service: chat.service, shared: chat, fromPractice: true, conversationID: id)
        }
    }
}

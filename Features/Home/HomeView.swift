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

    init(model: TodayModel, service: LessonsService, history: LessonHistoryStore, study: StudyModel,
         chat: ChatListModel, navigationClient: APIClient, navigation: HomeNavigationState,
         showAllCourses: @escaping () -> Void, showChatHistory: @escaping () -> Void, startStudy: @escaping () -> Void) {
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
        _preview = StateObject(wrappedValue: HomeLessonModel(service: service))
        _courses = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程加载失败，请重试。", fetch: service.courses
        ))
    }

    var body: some View {
        // 先用局部变量快照本次渲染对应的导航栈代次 ID，让内部所有 `.onAppear` 闭包捕获“自己所在那棵旧/新栈的 ID”，
        // 而不是在回调执行时动态读取最新的 `navigation.stackID`——这样旧栈在被替换卸载时若延迟触发 `onAppear`，
        // 状态机就能准确识别其为过期代次并忽略，既不会误标新栈就绪，也不会把首页 `.home` 高亮覆写成旧子页的 Tab。
        let currentStackID = navigation.stackID
        // 关键设计：
        // 1. 外层用稳定容器 `ZStack` 包裹内部 `NavigationStack`，避免 `TabView` 直接把内部 `NavigationStack`
        //    提升并锁死为 `UITabBarController` 的子控制器，从而保证更换 `.id(currentStackID)` 后新栈可正常响应后续 `push`；
        // 2. `.id(currentStackID)` 精确挂在 `HomeView` 内部的 `NavigationStack` 上，而不是挂在 `HomeView` 整体上，
        //    因此重置导航栈时 `HomeView` 持有的 courses / preview / dictation 三个 `@StateObject` 得以完整保留，不会销毁或闪烁。
        ZStack {
            NavigationStack(path: $navigation.path) {
                VStack(spacing: 0) {
                    header
                    LearningScroll {
                        search
                        summary
                        // 按既定空态取舍：没有阅读历史时整块不渲染，避免留下孤立的“继续学习”标题。
                        // 用户仍可通过“快捷练习 -> 全部 -> 学习历史”或“我的”Tab 查看历史记录。
                        if let recent = history.entries.first {
                            LearningSectionTitle(title: "继续学习", link: "学习历史", identifier: "home.history") {
                                open(.history)
                            }
                            resume(recent)
                        }
                        LearningSectionTitle(title: "快捷练习", link: "全部", identifier: "home.hub.practice") {
                            navigation.push(.practice)
                        }
                        PracticeEntryGrid(expanded: false, open: open)
                        LearningSectionTitle(title: "我的课程", link: "查看全部", identifier: "home.allCourses",
                                             action: showAllCourses)
                        courseList
                    }
                    .refreshable {
                        await model.refresh()
                        await model.refreshStreak()
                        await refreshCourses()
                    }
                }
                .buttonStyle(LearningPressStyle())
                .background(Tokens.Colors.background)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .toolbar(.hidden, for: .navigationBar)
                // 根页出现时带着所属栈快照 ID 上报：仅当前活跃栈会登记挂载就绪，且仅栈空时同步底栏高亮回 `.home`。
                .onAppear {
                    navigation.handleRootAppear(for: currentStackID)
                }
                .navigationDestination(for: HomePage.self) { page in
                    // 目的页出现时校验栈代次与栈顶一致性，防止已被 `resetToRoot()` 销毁的旧子页延迟覆写底栏高亮。
                    destination(page).onAppear {
                        navigation.handleDestinationAppear(page, for: currentStackID)
                    }
                }
                // 历史页内部的生词本和统计仍然使用 AppRoute，保留原来的二级导航能力。
                .navigationDestination(for: AppRoute.self) { route in
                    // 二级 AppRoute 目的页同样按栈代次与非空路径守卫，避免旧栈卸载时污染首页底栏高亮。
                    appDestination(route).onAppear {
                        navigation.handleAppRouteAppear(route, for: currentStackID)
                    }
                }
            }
            .id(currentStackID)
        }
        .tint(Tokens.Colors.primary)
        // 首次加载任务挂在 `.id(navigation.stackID)` 外层：重置内部 NavigationStack 回首页根页时，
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
                .foregroundStyle(Tokens.Colors.primary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Tokens.Colors.surfaceBlue, in: Capsule())
                .accessibilityIdentifier("home.streak")
            }
            Button { navigation.push(.app(.settings)) } label: {
                Image(systemName: "gearshape").font(.system(size: 22))
                    .foregroundStyle(Tokens.Colors.primary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("偏好设置").accessibilityIdentifier("home.settings")
        }
        .padding(.leading, 18).padding(.trailing, 10).padding(.top, 5).padding(.bottom, 10)
    }

    private var search: some View {
        let entry = AppNavigationEntry.homeDictionary
        return Button { navigation.push(.app(entry.route)) } label: {
            HStack(spacing: 10) {
                Image(systemName: entry.symbol).font(.system(size: 20)).accessibilityHidden(true)
                Text("查单词、释义和发音").designFont(14.72, relativeTo: .body)
            }
            // 搜索占位图标与提示文案采用统一的次要文字色，避免比正文标题更重。
            .foregroundStyle(LearningPalette.secondaryText)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: 14))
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
                }.accessibilityIdentifier("home.course.\(course.id)")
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
            .padding(.top, Tokens.Spacing.xs)
        } else if courses.isLoading || !courses.hasLoaded {
            AppStateView.loading(message: "正在读取课程…", compact: true)
                .padding(.top, Tokens.Spacing.xs)
        } else if courses.items.isEmpty {
            AppStateView.empty(
                symbol: "books.vertical",
                title: "暂无课程",
                message: "当前还没有可学习的课程。",
                compact: true
            )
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
        // 点击时才取历史第一项，确保刚在阅读器切过课、返回练习中心后使用的是新课文。
        // 所有导航推入均统一经由 HomeNavigationState.push，自动获得栈顶去重、重置期防重入与脱敏面包屑记录。
        switch route.destination {
        case .reader(let blind):
            guard let recent = history.entries.first else { return open(.lessons) }
            let detail = preview.detail?.id == recent.id ? preview.detail : nil
            let course = detail?.courseId ?? recent.courseId
            let title = courses.items.first { $0.id == course }?.title ?? (detail == nil ? nil : preview.courseTitle)
            let page = HomePage.reader(id: recent.id, course: course, title: title ?? "课程", blind: blind)
            // 仅确认本次点击真的会推入新页面时才清空听写草稿，避免重复点击拦截时误改草稿状态。
            guard navigation.canPush(page) else { return }
            dictation.resetDraftForReading()
            navigation.push(page)
        case .dictation:
            guard let recent = history.entries.first else { return open(.lessons) }
            navigation.push(.dictation(recent.id))
        case .lessons: showAllCourses()
        case .history: navigation.push(.app(.learningHistory))
        case .speaking: navigation.push(.speaking)
        case .grammar: navigation.push(.grammar)
        case .matching: navigation.push(.matching)
        case .chat: navigation.push(.chat(chat.currentConversationID))
        case .study, .wordbook, .notebook, .dictionary:
            assertionFailure("单词工具应由单词中心打开")
        }
    }

    private func appDestination(_ route: AppRoute) -> some View {
        // 首页与练习中心均隐藏了系统导航栏；推入依赖系统返回栏的目标页时必须显式恢复 .visible，
        // 避免 iOS 16-18 上导航栏隐藏状态向下泄漏导致返回按钮消失。
        AppDestinationView(route: route, client: navigationClient, lessonsService: service,
                           history: history, showAllCourses: showAllCourses, showChatHistory: showChatHistory)
            .toolbar(.visible, for: .navigationBar)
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Tokens.Colors.background)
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

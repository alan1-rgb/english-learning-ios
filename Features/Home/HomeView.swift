import SwiftUI

/// 今日摘要从服务端读取；开始学习切换到已有学习 Tab，避免创建两套互不知情的学习队列。
@MainActor
struct HomeView: View {
    @ObservedObject var model: TodayModel
    @ObservedObject var history: LessonHistoryStore
    @StateObject private var courses: CursorListModel<LessonCourse>
    let service: LessonsService
    // hub 只聚合现有页面；依赖从根 Tab 传入，以便共用账号、今日摘要和正在学习的队列。
    let hubs: LearningHubDependencies
    // 使用根视图传入的会话客户端打开词典，查词与课程服务保持同一个登录账号。
    let navigationClient: APIClient
    let showAllCourses: () -> Void
    // 路由共用根页面的 Tab 切换动作，避免在已有导航栈内嵌套聊天导航栈。
    let showChatHistory: () -> Void
    let startStudy: (StudyModel.Scope) -> Void

    init(model: TodayModel, service: LessonsService, history: LessonHistoryStore,
         hubs: LearningHubDependencies, navigationClient: APIClient,
         showAllCourses: @escaping () -> Void, showChatHistory: @escaping () -> Void,
         startStudy: @escaping (StudyModel.Scope) -> Void) {
        self.model = model
        self.service = service
        self.history = history
        self.hubs = hubs
        self.navigationClient = navigationClient
        self.showAllCourses = showAllCourses
        self.showChatHistory = showChatHistory
        self.startStudy = startStudy
        _courses = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程加载失败，请重试。", fetch: service.courses
        ))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                    dictionaryEntry
                    // 首页现有导航栈承担 hub 的进入和返回，不改学习 Tab 内部，也不新增底部 Tab。
                    // 入口始终显示：今日计划或课程接口失败时，用户仍能进入其他学习工具。
                    ForEach(LearningHub.allCases) { hub in
                        NavigationLink {
                            LearningHubView(hub: hub, dependencies: hubs)
                        } label: {
                            HubCard(title: hub.title, subtitle: hub.subtitle, symbol: hub.symbol)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.hub.\(hub.rawValue)")
                    }
                    // 最近课文入口只依赖本机历史，今日队列或课程接口失败也不会隐藏它。
                    if let recent = history.entries.first {
                        NavigationLink {
                            LessonView(lessonId: recent.id, courseId: recent.courseId,
                                       courseTitle: courses.items.first { $0.id == recent.courseId }?.title ?? "课程",
                                       service: service)
                        } label: {
                            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                                Label("继续学习", systemImage: "book")
                                    .fontWeight(.semibold)
                                Text(recent.title)
                                Text("版本 \(recent.version) · 最近打开")
                                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .speakerCard()
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.continueLesson")
                    }
                    courseSection
                    if let queue = model.queue {
                        if !queue.schedulingEnabled {
                            Text("自动调度尚未开启，暂时无法评级。可先选词书、查词或查看计划。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        }
                        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                            Text("今日新词")
                                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                            Text("\(queue.newWordsUsed) / \(queue.dailyNewLimit)")
                                .designFont(Tokens.Typography.titleSize, relativeTo: .largeTitle, weight: .bold)
                                .monospacedDigit()
                            // 额度可能为 0；进度条用至少 1 作分母，文字仍忠实显示服务器额度。
                            ProgressView(value: Double(min(queue.newWordsUsed, queue.dailyNewLimit)),
                                         total: Double(max(1, queue.dailyNewLimit)))
                                .accessibilityLabel("今日新词进度")
                                .accessibilityValue("\(queue.newWordsUsed) / \(queue.dailyNewLimit)")
                            Text("\(queue.localDate) · \(queue.timezone)")
                            Text("首次有效学习才计入进度，浏览与收藏不消耗额度。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // 摘要卡交由共用容器提供 16pt 留白和灰色表面，数据与进度计算保持原样。
                        .speakerCard()
                        HStack {
                            Label("到期复习", systemImage: "clock")
                            Spacer()
                            Text(model.dueCountText).monospacedDigit().fontWeight(.semibold)
                        }
                        // 对齐 Web：关闭调度仍允许进入学习查看词条，评级由学习页单独限制。
                        // 同一组入口分别使用实心主按钮与描边次按钮，点击仍进入原来的学习范围。
                        Button("开始闪卡学习 →") { startStudy(.all) }
                            .buttonStyle(.appPrimary)
                            .accessibilityIdentifier("home.startStudy")
                        Button("到期复习") { startStudy(.due) }
                            .buttonStyle(.appSecondary)
                        Text("到期学习 / 重学 → 到期复习 → 新词。最多展示当前 100 项，完成后重新读取后续队列。")
                            .foregroundStyle(Tokens.Colors.textSecondary)
                        if queue.items.isEmpty {
                            Text("当前没有待学词。可以选择词书，或稍后回来复习。")
                        }
                    }
                    if model.isLoading && model.queue == nil {
                        ProgressView("正在读取今日计划…")
                    }
                    if let message = model.errorMessage {
                        Text(message).accessibilityIdentifier("home.error")
                    }
                    Button("刷新队列") { Task { await model.refresh() } }
                        .buttonStyle(.appSecondary)
                        .disabled(model.isLoading)
                }
                .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                .padding(Tokens.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Tokens.Colors.background)
            .navigationTitle("今日")
            .navigationDestination(for: AppRoute.self) { route in
                AppDestinationView(route: route, client: navigationClient, lessonsService: service,
                                   history: history, showAllCourses: showAllCourses,
                                   showChatHistory: showChatHistory)
            }
            .refreshable {
                await model.refresh()
                await courses.refresh()
                await loadCoursePreview()
            }
            .task { await loadCoursePreview() }
            .task { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        // 沿用首页注入的网络配置，设置页只负责自己的账号快照与保存状态。
                        SettingsView(service: model.settingsService)
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("home.settings")
                }
            }
        }
    }

    private var dictionaryEntry: some View {
        let entry = AppNavigationEntry.homeDictionary
        // 这是外观类似查词框的导航入口；点击后才在现有词典页输入，避免维护两份搜索状态。
        // 复用 Speaker 输入框的留白、边框和圆角，VoiceOver 则明确告知它会打开词典。
        return NavigationLink(value: entry.route) {
            HStack(spacing: Tokens.Spacing.sm) {
                Image(systemName: entry.symbol)
                Text("输入英文单词，查看释义和发音")
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .speakerInputStyle(label: entry.title)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查词")
        .accessibilityHint("打开词典，可查词或按标签浏览词库")
        .accessibilityIdentifier("home.dictionary")
    }

    private var courseSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            HStack {
                Text("我的课程")
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                Spacer()
                // 查看全部进入现有课文 Tab，保持单一的课程列表入口。
                Button("查看全部", action: showAllCourses)
                    .accessibilityIdentifier("home.allCourses")
            }
            ForEach(Array(courses.items.prefix(3))) { course in
                NavigationLink {
                    CourseLessonsView(course: course, service: service, history: history)
                } label: {
                    HStack {
                        Text(course.title).fontWeight(.semibold)
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .speakerCard()
                }
                .buttonStyle(.plain)
            }
            if let message = courses.errorMessage {
                Text(message)
                Button("重试加载课程") {
                    Task {
                        await courses.retry()
                        await loadCoursePreview()
                    }
                }
                .disabled(courses.isLoading)
            } else if courses.isLoading || !courses.hasLoaded {
                ProgressView("正在读取课程…")
            } else if courses.items.isEmpty {
                Text("暂无课程。")
            }
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
    }

    private func loadCoursePreview() async {
        await courses.loadIfNeeded()
        // 短页补齐复用分页模型的取消和游标前进检查，退出账号后不会反复请求旧会话。
        await courses.loadRemainingPages(untilCount: 3)
    }
}

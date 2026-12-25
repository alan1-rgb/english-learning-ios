#if DEBUG
import SwiftUI

/// 调试截图专用路由宿主：
/// 1. 对于一级 Tab 及首页栈内页面（home / practice-center / chat-list / study-* / lessons / me），
///    直接挂载真实的 `RootTabView`，确保截图与用户日常使用的根壳层 100% 一致；
/// 2. 对于二/三级详情页，使用相同的 `RootTabLayout` + `CapsuleTabBar` 外框，
///    并通过预置一层路径的 `NavigationStack` 推入目标页面，真实还原系统返回按钮、标题栏与底栏高亮态；
///    其中阅读器、盲听与逐句听写页会自动通过 `LessonHidesRootTabBar()` 隐藏底栏。
@MainActor
struct DebugRouteHostView: View {
    let runtime: DebugSeedRuntime

    var body: some View {
        switch runtime.launch.route {
        case .login:
            // login 路由在 AuthRootView 的 .signedOut 阶段已经直接渲染 LoginView，此处仅作完备性兜底。
            LoginView(session: runtime.authSession)

        case .home:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .home
            )

        case .practiceCenter:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .home,
                initialHomePages: [.practice]
            )

        case .chatList:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .chat
            )

        case .studyFlashcard:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .study,
                initialStudyMode: .flashcard,
                autoFlipFirstStudyCard: false
            )

        case .studyFlashcardBack:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .study,
                initialStudyMode: .flashcard,
                autoFlipFirstStudyCard: true
            )

        case .studySpelling:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .study,
                initialStudyMode: .spelling,
                autoFlipFirstStudyCard: false
            )

        case .lessons:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .lessons
            )

        case .me:
            RootTabView(
                service: runtime.studyService,
                history: runtime.lessonHistory,
                offlineCache: runtime.offlineCache,
                offlineReviewQueue: runtime.offlineReviewQueue,
                initialTab: .me
            )

        default:
            DebugDetailRouteShell(runtime: runtime, route: runtime.launch.route)
        }
    }
}

/// 二/三级详情页统一外壳：复用全站同一个 `RootTabLayout` 与 `CapsuleTabBar`，
/// 并把目标页作为 `NavigationStack` 的已推入目的地展示，避免和真实二级页面的顶栏高度或返回箭头有差异。
@MainActor
private struct DebugDetailRouteShell: View {
    let runtime: DebugSeedRuntime
    let route: DebugSeedRoute

    @State private var selection: AppTab
    /// 预置单层导航路径，让系统自动渲染真实二级页面的 `< 返回` 按钮。
    @State private var pushedPath: [Bool] = [true]
    @StateObject private var today: TodayModel
    @StateObject private var study: StudyModel
    @StateObject private var dictationSession = PracticeDictationSession()
    @StateObject private var speakingTasksStore: SpeakingTasksModel
    @StateObject private var speakingTaskDetail: SpeakingTaskDetailModel
    @StateObject private var wordbookList: WordbookListModel
    @StateObject private var notebook: NotebookModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @StateObject private var chatList: ChatListModel
    @State private var showsChatCreation = true

    private let scopedClient: APIClient
    private let lessonsService: LessonsService
    private let chatService: ChatService
    private let dictionaryService: DictionaryService
    private let wordbookService: WordbookService
    private let speakingTasksService: SpeakingTasksService

    init(runtime: DebugSeedRuntime, route: DebugSeedRoute) {
        self.runtime = runtime
        self.route = route
        _selection = State(initialValue: route.highlightedTab)

        let scoped = runtime.client.scopedToCurrentSession()
        self.scopedClient = scoped
        self.lessonsService = LessonsService(
            client: scoped,
            history: runtime.lessonHistory,
            offlineCache: runtime.offlineCache
        )
        self.chatService = ChatService(client: scoped)
        self.dictionaryService = DictionaryService(client: scoped)
        let wbService = WordbookService(client: scoped)
        self.wordbookService = wbService
        let spService = SpeakingTasksService(client: scoped)
        self.speakingTasksService = spService

        _today = StateObject(wrappedValue: TodayModel(service: runtime.studyService))
        _study = StateObject(wrappedValue: StudyModel(service: runtime.studyService))
        let store = SpeakingTasksModel(service: spService)
        _speakingTasksStore = StateObject(wrappedValue: store)
        _speakingTaskDetail = StateObject(wrappedValue: SpeakingTaskDetailModel(
            task: DebugSeedFixtures.primarySpeakingTask,
            service: spService,
            onCompletion: { _ in }
        ))
        _wordbookList = StateObject(wrappedValue: WordbookListModel(service: wbService))
        // 路由直达与业务页共用真实模型；所有请求仍通过隔离的离线客户端。
        _notebook = StateObject(wrappedValue: NotebookModel(service: NotebookService(client: scoped)))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: DictionaryService(client: scoped)))
        _chatList = StateObject(wrappedValue: ChatListModel(service: ChatService(client: scoped)))
    }

    var body: some View {
        RootTabLayout {
            NavigationStack(path: $pushedPath) {
                // 根占位只提供返回层级语义，用户进入截图时直接落在推入的目标页上。
                Color.clear
                    .appPageCanvas()
                    .navigationTitle(route.highlightedTab.title)
                    .navigationDestination(for: Bool.self) { _ in
                        destinationView
                    }
            }
            .tint(Tokens.Colors.primary)
            .appBottomScrollEdgeEffect(for: .bottom)
        } bar: {
            RootTabBarDock(selection: $selection)
        }
    }

    /// 供「单词中心」等聚合页使用的共享依赖集合。
    private var hubDependencies: LearningHubDependencies {
        LearningHubDependencies(
            client: scopedClient,
            today: today,
            study: study,
            lessons: lessonsService,
            history: runtime.lessonHistory,
            chat: chatService,
            dictionary: dictionaryService,
            showAllCourses: {},
            showChatHistory: {},
            showStudy: {},
            offlineCache: runtime.offlineCache,
            offlineReviewQueue: runtime.offlineReviewQueue
        )
    }

    @ViewBuilder
    private var destinationView: some View {
        switch route {
        case .wordsCenter:
            LearningHubView(hub: .words, dependencies: hubDependencies)

        case .dictionary:
            // 传入前缀 "res" 贴合真实用户输入前缀联想的场景，稳定命中 5 条丰富词条并展示下方分类浏览快捷标签。
            DictionaryLookupView(
                service: dictionaryService,
                initialQuery: "res",
                showsTagBrowsing: true,
                title: "查词"
            )

        case .dictionaryTags:
            DictionaryTagsView(service: dictionaryService)

        case .wordDetail:
            DictionaryWordDetailView(
                wordID: DebugSeedFixtures.primaryWordID,
                service: dictionaryService
            )

        case .chatDetail:
            ChatHistoryView(
                model: ChatHistoryModel(
                    conversationId: DebugSeedFixtures.primaryConversationID,
                    service: chatService,
                    replyPreferences: runtime.chatPreferences
                ),
                service: chatService,
                switchScenario: {},
                newConversation: {},
                showHistory: {}
            )

        case .chatCreation:
            ChatView(service: chatService, shared: chatList, fromPractice: true)
                .sheet(isPresented: $showsChatCreation) {
                    ChatCreationView(model: chatList) { _ in showsChatCreation = false }
                }

        case .dictionaryBrowse:
            DictionaryBrowseView(tag: nil, service: dictionaryService)

        case .notebookWordDetail:
            NotebookWordDetailView(model: notebook, pronunciation: pronunciation)
                .task {
                    await notebook.loadIfNeeded()
                    notebook.selectedWord = notebook.words.first
                }

        case .notebookPractice:
            NotebookPracticeView(source: .favorite, service: NotebookService(client: scopedClient))

        case .speakingTaskHistory:
            SpeakingTaskHistoryView(model: speakingTasksStore)
                .task { await speakingTasksStore.refreshHistory() }

        case .offlineContent:
            OfflineContentView(store: runtime.offlineCache, reviewQueue: runtime.offlineReviewQueue)

        case .notebook:
            NotebookView(service: NotebookService(client: scopedClient))

        case .wordbook:
            WordbookView(service: wordbookService)

        case .wordbookWords:
            WordbookWordsView(
                book: DebugSeedFixtures.primaryWordbook,
                service: wordbookService,
                listModel: wordbookList,
                membershipChanged: {}
            )
            .task { await wordbookList.refresh() }

        case .speakingTasks:
            SpeakingTasksView(service: speakingTasksService)

        case .speakingTaskDetail:
            SpeakingTaskDetailView(
                model: speakingTaskDetail,
                store: speakingTasksStore,
                onStartChat: { _ in }
            )
            .task { await speakingTasksStore.refresh() }

        case .courseLessons:
            CourseLessonsView(
                course: DebugSeedFixtures.primaryCourse,
                service: lessonsService,
                history: runtime.lessonHistory,
                showsCourseTitle: true
            )

        case .lessonReader:
            LessonView(
                lessonId: DebugSeedFixtures.primaryLessonID,
                courseId: DebugSeedFixtures.primaryCourseID,
                courseTitle: DebugSeedFixtures.primaryCourse.title,
                service: lessonsService,
                initialBlindMode: false
            )

        case .lessonListening:
            LessonView(
                lessonId: DebugSeedFixtures.primaryLessonID,
                courseId: DebugSeedFixtures.primaryCourseID,
                courseTitle: DebugSeedFixtures.primaryCourse.title,
                service: lessonsService,
                initialBlindMode: true
            )

        case .dictation:
            PracticeDictationView(
                id: DebugSeedFixtures.primaryLessonID,
                service: lessonsService,
                session: dictationSession
            )
            .modifier(LessonHidesRootTabBar())

        case .grammar:
            GrammarView(service: GrammarService(client: scopedClient))

        case .grammarDetail:
            GrammarDetailView(
                pointId: DebugSeedFixtures.primaryGrammarPointID,
                service: GrammarService(client: scopedClient),
                onAttemptSaved: {}
            )

        case .matching:
            MatchingView(service: MatchingService(client: scopedClient), debugAutoStart: true)

        case .learningHistory:
            LearningHistoryView(
                history: runtime.lessonHistory,
                service: lessonsService,
                showAllCourses: {},
                showChatHistory: {},
                showStudy: {},
                today: today
            )
            .task { await today.refresh() }

        case .statistics:
            StatisticsView(service: StatisticsService(client: scopedClient))

        case .settings:
            SettingsView(
                service: SettingsService(client: scopedClient),
                title: "偏好设置",
                displayPreferences: runtime.displayPreferences,
                chatPreferences: runtime.chatPreferences
            )

        case .login, .home, .practiceCenter, .chatList,
             .studyFlashcard, .studyFlashcardBack, .studySpelling, .lessons, .me:
            EmptyView()
        }
    }
}
#endif

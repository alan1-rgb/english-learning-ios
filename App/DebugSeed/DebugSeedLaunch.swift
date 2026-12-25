#if DEBUG
import Foundation
import SwiftUI

/// 调试截图模式下支持的全部 35 个页面路由。
/// 每个 rawValue 都与 CI 脚本 `Scripts/capture_simulator_screenshots.py` 中的 `--debug-route` 参数一一对应。
enum DebugSeedRoute: String, CaseIterable, Equatable {
    /// 01 登录页（未登录态）
    case login = "login"
    /// 02 首页（今日）
    case home = "home"
    /// 03 练习中心
    case practiceCenter = "practice-center"
    /// 04 单词中心
    case wordsCenter = "words-center"
    /// 05 查词页（带默认搜索结果）
    case dictionary = "dictionary"
    /// 06 按标签浏览词库
    case dictionaryTags = "dictionary-tags"
    /// 07 单词详情页
    case wordDetail = "word-detail"
    /// 08 AI 对话列表页
    case chatList = "chat-list"
    /// 09 AI 聊天详情页
    case chatDetail = "chat-detail"
    /// 10 单词学习 · 闪卡正面
    case studyFlashcard = "study-flashcard"
    /// 11 单词学习 · 闪卡背面评分
    case studyFlashcardBack = "study-flashcard-back"
    /// 12 单词学习 · 拼写练习
    case studySpelling = "study-spelling"
    /// 13 生词本
    case notebook = "notebook"
    /// 14 词书管理
    case wordbook = "wordbook"
    /// 15 词书内单词列表
    case wordbookWords = "wordbook-words"
    /// 16 口语任务列表
    case speakingTasks = "speaking-tasks"
    /// 17 口语任务详情与复盘
    case speakingTaskDetail = "speaking-task-detail"
    /// 18 我的课程
    case lessons = "lessons"
    /// 19 课程目录（课文列表）
    case courseLessons = "course-lessons"
    /// 20 课文阅读器（阅读模式）
    case lessonReader = "lesson-reader"
    /// 21 课文阅读器（盲听模式）
    case lessonListening = "lesson-listening"
    /// 22 逐句听写
    case dictation = "dictation"
    /// 23 语法练习列表
    case grammar = "grammar"
    /// 24 语法详情与单题练习
    case grammarDetail = "grammar-detail"
    /// 25 词汇配对（开局网格态）
    case matching = "matching"
    /// 26 我的
    case me = "me"
    /// 27 学习历史
    case learningHistory = "learning-history"
    /// 28 学习统计（概览）
    case statistics = "statistics"
    /// 29 偏好设置
    case settings = "settings"
    // 30–35：补齐独立二级页面和新建聊天抽屉，继续使用同一套隔离数据。
    case chatCreation = "chat-creation"
    case dictionaryBrowse = "dictionary-browse"
    case notebookWordDetail = "notebook-word-detail"
    case notebookPractice = "notebook-practice"
    case speakingTaskHistory = "speaking-task-history"
    case offlineContent = "offline-content"

    /// 决定该页面在底部胶囊导航栏中的高亮 Tab（如果该页本身隐藏底栏，这个值仅作兜底）。
    var highlightedTab: AppTab {
        switch self {
        case .login, .home, .practiceCenter, .grammar, .grammarDetail, .matching:
            return .home
        case .wordsCenter, .dictionary, .dictionaryTags, .wordDetail,
             .studyFlashcard, .studyFlashcardBack, .studySpelling, .notebook, .dictionaryBrowse, .notebookWordDetail, .notebookPractice:
            return .study
        case .chatList, .chatDetail, .speakingTasks, .speakingTaskDetail, .chatCreation, .speakingTaskHistory:
            return .chat
        case .lessons, .courseLessons, .lessonReader, .lessonListening, .dictation:
            return .lessons
        case .wordbook, .wordbookWords, .me, .learningHistory, .statistics, .settings, .offlineContent:
            return .me
        }
    }
}

/// 启动参数解析器：把命令行参数转换成结构化的调试种子配置。
/// 只有在显式传入 `--debug-seed` 时才返回有效配置，普通启动或运行普通单测时一律返回 nil，保证零副作用。
struct DebugSeedLaunch: Equatable {
    /// 种子模式下的固定内存令牌（不会写入 Keychain，也不会发往真实后端）。
    static let seedToken = "debug-seed-token"
    /// 种子模式下的默认演示账号名，用于激活本机隔离存储命名空间。
    static let seedUsername = "demo"

    /// 本次启动要直达的目标页面路由。
    let route: DebugSeedRoute

    /// 当前进程启动参数解析出的调试种子配置；普通运行时为 nil。
    static var current: DebugSeedLaunch? {
        parse(arguments: ProcessInfo.processInfo.arguments)
    }

    /// 纯函数解析方法：把参数数组作为显式输入，方便 XCTest 直接测试各种参数组合。
    static func parse(arguments: [String]) -> DebugSeedLaunch? {
        // 没有显式传入 --debug-seed 时立即退出，确保默认 Debug 启动完全走真实生产逻辑。
        guard arguments.contains("--debug-seed") else { return nil }

        // 查找 `--debug-route` 后紧跟的路由名，也兼容 `--debug-route=<route>` 写法。
        var rawRoute: String?
        for (index, arg) in arguments.enumerated() {
            if arg == "--debug-route", index + 1 < arguments.count {
                rawRoute = arguments[index + 1]
                break
            }
            if arg.hasPrefix("--debug-route=") {
                rawRoute = String(arg.dropFirst("--debug-route=".count))
                break
            }
        }

        // 未指定或无法识别的路由安全回退到首页，避免调试截图崩溃。
        let resolvedRoute = rawRoute.flatMap(DebugSeedRoute.init(rawValue:)) ?? .home
        return DebugSeedLaunch(route: resolvedRoute)
    }
}

/// 调试种子运行时容器：统一创建并强持有本次截图所需的全部隔离依赖。
/// 包括：内存 Token、隔离 UserDefaults（不影响模拟器默认配置）、预填 2 篇课文的本机历史和离线 URLSession。
@MainActor
final class DebugSeedRuntime {
    /// 启动配置（包含目标页面路由）。
    let launch: DebugSeedLaunch
    /// 隔离的 UserDefaults suite，每次启动使用独立名称，避免不同路由或前次运行互相污染。
    let defaults: UserDefaults
    /// 本机深色模式偏好：因使用空白 UserDefaults，preferredColorScheme 保持 nil（跟随系统），
    /// 这样 CI 通过 `xcrun simctl ui appearance light/dark` 即可实时切换浅/深色外观。
    let displayPreferences: AppDisplayPreferences
    /// 本机聊天回复语言与自动朗读偏好（隔离存储）。
    let chatPreferences: ChatReplyPreferences
    /// 账号级朗读偏好（隔离存储并预先激活演示账号）。
    let readingPreferences: TTSReadingPreferences
    /// 账号级本机阅读历史（隔离存储，预写入 2 篇课文快照以渲染「继续学习」卡与「学习历史」页）。
    let lessonHistory: LessonHistoryStore
    /// 账号级离线缓存仓库（隔离在独立临时目录与独立 UserDefaults，避免污染真实沙盒）。
    let offlineCache: OfflineCacheStore
    /// 账号级待同步闪卡评分队列（绑定到上述隔离 `offlineCache`）。
    let offlineReviewQueue: OfflineReviewQueueStore
    /// 内存 Token 存储：login 路由传 nil 保持未登录态，其余路由传固定假 token 直接进入已登录态。
    let tokenStore: InMemoryTokenStore
    /// 挂载了 `DebugSeedURLProtocol` 的离线网络会话，100% 拦截全部请求不触网。
    let session: URLSession
    /// 统一使用离线会话的 APIClient。
    let client: APIClient
    /// 业务学习服务（供 AuthRootView / RootTabView 注入）。
    let studyService: StudyService
    /// 认证会话对象（驱动 AuthRootView 停在登录页或自动恢复为已登录态）。
    let authSession: AuthSession

    init(launch: DebugSeedLaunch, sessionContext: SessionContext = .shared) {
        self.launch = launch

        // 为本次种子启动创建独享的 UserDefaults 空间，防止读取或改写模拟器上的常规用户数据。
        let suiteName = "debug.seed.\(UUID().uuidString)"
        let isolatedDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        isolatedDefaults.removePersistentDomain(forName: suiteName)
        self.defaults = isolatedDefaults

        self.displayPreferences = AppDisplayPreferences(defaults: isolatedDefaults)
        self.chatPreferences = ChatReplyPreferences(defaults: isolatedDefaults)
        self.readingPreferences = TTSReadingPreferences(defaults: isolatedDefaults)
        self.lessonHistory = LessonHistoryStore(defaults: isolatedDefaults)
        let isolatedOfflineRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("debug-seed-offline-\(UUID().uuidString)", isDirectory: true)
        self.offlineCache = OfflineCacheStore(
            defaults: isolatedDefaults,
            rootDirectory: isolatedOfflineRoot
        )
        self.offlineReviewQueue = OfflineReviewQueueStore(offlineCache: self.offlineCache)

        // 若目标页面不是登录页，提前写入假 token 并预填充本机朗读偏好和 2 篇阅读历史快照。
        let isSignedInRoute = launch.route != .login
        let initialToken: String? = isSignedInRoute ? DebugSeedLaunch.seedToken : nil
        self.tokenStore = InMemoryTokenStore(token: initialToken)

        if isSignedInRoute {
            readingPreferences.activate(username: DebugSeedLaunch.seedUsername, token: DebugSeedLaunch.seedToken)
            lessonHistory.activate(username: DebugSeedLaunch.seedUsername, token: DebugSeedLaunch.seedToken)
            offlineCache.activate(username: DebugSeedLaunch.seedUsername, token: DebugSeedLaunch.seedToken)
            offlineReviewQueue.syncAccountBinding()
            // 先记录已完成课文，再记录学习中课文；record 会把最新条目排在数组第一位，
            // 因此首页与「我的课程」的「继续学习」卡会稳定展示正在学习的那一篇。
            lessonHistory.record(DebugSeedFixtures.completedLessonDetail, generation: lessonHistory.generation)
            lessonHistory.record(DebugSeedFixtures.learningLessonDetail, generation: lessonHistory.generation)
        }

        // 创建离线 URLSession 与 APIClient，彻底拦截所有 HTTP / SSE / 媒体下载请求。
        let seedSession = DebugSeedURLProtocol.makeSeedSession()
        self.session = seedSession
        let apiClient = APIClient(tokenStore: tokenStore, session: seedSession, sessionContext: sessionContext)
        self.client = apiClient
        self.studyService = StudyService(client: apiClient)
        self.authSession = AuthSession(
            tokenStore: tokenStore,
            service: AuthService(client: apiClient),
            sessionContext: sessionContext,
            readingPreferences: readingPreferences,
            lessonHistory: lessonHistory,
            offlineCache: offlineCache,
            offlineReviewQueue: offlineReviewQueue
        )
    }
}
#endif

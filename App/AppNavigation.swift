import SwiftUI

/// 路由描述“要打开哪个页面”，不保存页面状态，也不会在创建入口时发出网络请求。
/// 首页与“我的”各自注册这些路由，因此返回时会回到发起跳转的那个 Tab。
enum AppRoute: String, Hashable {
    case dictionary
    case learningHistory
    case statistics
    case notebook
    /// 词书管理路由：与原型的“内容管理 -> 词书管理”对应，复用已有的 WordbookView。
    case wordbook
    case importHelp
    case offlineStatus
    case settings

    /// 仅「导入提示」保留底部说明弹层；「离线内容」已升级为直连 `OfflineCacheStore` 的真实二级页面。
    var noticeContent: AppNavigationNotice? {
        switch self {
        case .importHelp:
            return AppNavigationNotice(
                id: rawValue,
                title: "导入提示",
                symbol: "info.circle",
                message: "请在 Web 端登录同一账号并导入学习内容。iOS 端暂不支持导入。"
            )
        default:
            return nil
        }
    }
}

/// “我的”页中“离线内容”和“导入提示”的底部说明弹层数据，保持纯值类型以便绑定 .sheet(item:)。
struct AppNavigationNotice: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let message: String
}

/// “我的”页面的分组结构：界面按分组渲染圆角卡片，测试也直接读取这份分组配置。
struct AppNavigationSection: Identifiable, Equatable {
    let id: String
    let title: String
    let entries: [AppNavigationEntry]
}

/// 把入口文案与目标路由放在一起，界面和测试读取同一份配置，避免显示“生词”却打开词书。
struct AppNavigationEntry: Identifiable, Equatable {
    let title: String
    let symbol: String
    let route: AppRoute

    var id: String { route.rawValue }

    static let homeDictionary = AppNavigationEntry(
        title: "查词", symbol: "magnifyingglass", route: .dictionary
    )

    // 学习历史与“我的”都将 Notebook 称为“生词本”；这里只改用户看到的名称，路由标识保持稳定。
    // 聊天记录由根页面切换到已有聊天 Tab，生词本继续打开原来的 NotebookView。
    static let learningHistoryEntries: [AppNavigationEntry] = [
        .init(title: "生词本", symbol: "book.closed", route: .notebook),
        .init(title: "学习统计", symbol: "chart.bar.xaxis", route: .statistics)
    ]

    /// 按原型拆分为“学习记录 / 内容管理 / 系统”三组，数组顺序决定卡片与行的展示顺序。
    static let meSections: [AppNavigationSection] = [
        AppNavigationSection(
            id: "records",
            title: "学习记录",
            entries: [
                .init(title: "学习历史", symbol: "clock.arrow.circlepath", route: .learningHistory),
                .init(title: "学习统计", symbol: "chart.bar.xaxis", route: .statistics),
                .init(title: "生词本", symbol: "book.closed", route: .notebook)
            ]
        ),
        AppNavigationSection(
            id: "content",
            title: "内容管理",
            entries: [
                .init(title: "词书管理", symbol: "books.vertical", route: .wordbook),
                .init(title: "离线内容", symbol: "wifi.slash", route: .offlineStatus),
                .init(title: "导入提示", symbol: "info.circle", route: .importHelp)
            ]
        ),
        AppNavigationSection(
            id: "system",
            title: "系统",
            entries: [
                .init(title: "偏好设置", symbol: "gearshape.fill", route: .settings)
            ]
        )
    ]

    // 扁平列表直接由三分组展开生成，确保单测与旧代码读取的顺序和分组页面完全一致。
    static let meEntries: [AppNavigationEntry] = meSections.flatMap(\.entries)
}

/// 集中把路由解析为现有页面；client 已在根视图绑定登录代次，子服务继续沿用同一账号。
/// 此处不建立新的导航栈，系统会自动提供返回按钮，并保留来源页的滚动及学习状态。
@MainActor
struct AppDestinationView: View {
    let route: AppRoute
    let client: APIClient
    // 所有入口沿用根视图的历史与课文服务，共享阅读保存队列和播放器协调状态。
    let lessonsService: LessonsService
    let history: LessonHistoryStore
    let showAllCourses: () -> Void
    let showChatHistory: () -> Void
    /// 可选的切换学习 Tab 闭包、今日摘要模型、离线缓存仓库与 O3 待同步评分依赖：默认值为 nil 以兼容只需基础路由的调用点。
    var showStudy: (() -> Void)? = nil
    var today: TodayModel? = nil
    var offlineCache: OfflineCacheStore? = nil
    var offlineReviewQueue: OfflineReviewQueueStore? = nil
    var offlineReviewSync: OfflineReviewSyncCoordinator? = nil

    var body: some View {
        switch route {
        case .dictionary:
            DictionaryView(service: DictionaryService(client: client))
        case .learningHistory:
            LearningHistoryView(
                history: history,
                service: lessonsService,
                showAllCourses: showAllCourses,
                showChatHistory: showChatHistory,
                showStudy: showStudy,
                today: today
            )
        case .statistics:
            StatisticsView(service: StatisticsService(client: client))
        case .notebook:
            NotebookView(service: NotebookService(client: client))
        case .wordbook:
            WordbookView(service: WordbookService(client: client))
        case .importHelp:
            // 保留旧路由的兜底页面，确保通过 NavigationLink(value:) 直接跳转时仍可展示真实说明并返回。
            let content = route.noticeContent
            notice(title: content?.title ?? "", message: content?.message ?? "")
        case .offlineStatus:
            // 直连当前账号的 OfflineCacheStore 与 O3 待同步评分队列/同步协调器；未注入时由宿主安全持有未绑定实例。
            OfflineContentRouteHost(
                store: offlineCache,
                reviewQueue: offlineReviewQueue,
                syncCoordinator: offlineReviewSync
            )
        case .settings:
            SettingsView(service: SettingsService(client: client))
        }
    }

    private func notice(title: String, message: String) -> some View {
        PlaceholderPage(title: title, message: message)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("destination.\(route.rawValue)")
    }
}

/// 离线内容路由宿主：有外部注入的账号仓库时直接透传，缺省（孤立预览/旧测试）时用 `@StateObject` 持有稳定的未绑定实例。
@MainActor
private struct OfflineContentRouteHost: View {
    let store: OfflineCacheStore?
    let reviewQueue: OfflineReviewQueueStore?
    let syncCoordinator: OfflineReviewSyncCoordinator?
    @StateObject private var fallbackStore = OfflineCacheStore()

    var body: some View {
        OfflineContentView(
            store: store ?? fallbackStore,
            reviewQueue: reviewQueue,
            syncCoordinator: syncCoordinator
        )
    }
}

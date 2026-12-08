import SwiftUI

/// 路由描述“要打开哪个页面”，不保存页面状态，也不会在创建入口时发出网络请求。
/// 首页与“我的”各自注册这些路由，因此返回时会回到发起跳转的那个 Tab。
enum AppRoute: String, Hashable {
    case dictionary
    case learningHistory
    case statistics
    case notebook
    case importHelp
    case offlineStatus
    case settings
}

/// 把入口文案与目标路由放在一起，界面和测试读取同一份配置，避免显示“生词”却打开词书。
struct AppNavigationEntry: Identifiable {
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

    // 数组顺序就是“我的”列表顺序；尚未开放的导入、离线功能仍有可返回的说明页。
    static let meEntries: [AppNavigationEntry] = [
        .init(title: "学习历史", symbol: "clock.arrow.circlepath", route: .learningHistory),
        .init(title: "学习统计", symbol: "chart.bar.xaxis", route: .statistics),
        .init(title: "生词本", symbol: "book.closed", route: .notebook),
        .init(title: "导入提示", symbol: "info.circle", route: .importHelp),
        .init(title: "离线内容", symbol: "wifi.slash", route: .offlineStatus),
        .init(title: "设置", symbol: "gearshape", route: .settings)
    ]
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

    var body: some View {
        switch route {
        case .dictionary:
            DictionaryView(service: DictionaryService(client: client))
        case .learningHistory:
            LearningHistoryView(history: history, service: lessonsService,
                                showAllCourses: showAllCourses, showChatHistory: showChatHistory)
        case .statistics:
            StatisticsView(service: StatisticsService(client: client))
        case .notebook:
            NotebookView(service: NotebookService(client: client))
        case .importHelp:
            notice(title: "导入提示", message: "请在 Web 端登录同一账号并导入学习内容。iOS 端暂不支持导入。")
        case .offlineStatus:
            // 这里只说明功能状态，不把系统临时缓存当作可用的离线下载内容，也不请求下载接口。
            notice(title: "离线内容", message: "离线下载暂未开放。目前查看学习内容需要网络连接。")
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

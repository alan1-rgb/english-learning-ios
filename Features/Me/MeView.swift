import SwiftUI

/// “我的”只聚合导航入口；进入统计、笔记本或设置后，由已有页面加载各自的数据。
@MainActor
struct MeView: View {
    let client: APIClient
    // 从根 Tab 传入同一套依赖；历史页不能另建存储，否则无法跟随账号和课文更新。
    let lessonsService: LessonsService
    let history: LessonHistoryStore
    let showAllCourses: () -> Void
    let showChatHistory: () -> Void

    var body: some View {
        NavigationStack {
            List(AppNavigationEntry.meEntries) { entry in
                // 使用与 XCTest 相同的入口配置；NavigationLink 的值由下方 destination 统一解析。
                NavigationLink(value: entry.route) {
                    Label(entry.title, systemImage: entry.symbol)
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .listRowBackground(Tokens.Colors.card)
                .accessibilityIdentifier("me.\(entry.id)")
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Tokens.Colors.background)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .tint(Tokens.Colors.primary)
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .navigationTitle("我的")
            .navigationDestination(for: AppRoute.self) { route in
                AppDestinationView(route: route, client: client, lessonsService: lessonsService,
                                   history: history, showAllCourses: showAllCourses,
                                   showChatHistory: showChatHistory)
            }
        }
    }
}

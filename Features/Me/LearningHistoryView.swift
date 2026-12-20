import SwiftUI

/// 直接观察登录会话的本机历史；沿用“我的”导航栈，进入课文后可由系统返回此页。
@MainActor
struct LearningHistoryView: View {
    @ObservedObject var history: LessonHistoryStore
    let service: LessonsService
    let showAllCourses: () -> Void
    let showChatHistory: () -> Void

    var body: some View {
        let presentation = LearningHistoryPresentation(entries: history.entries)
        List {
            Section {
                ForEach(presentation.rows) { row in
                    NavigationLink {
                        // 快照没有课程名称，但保存了课程 ID；与首页一样使用通用标题，
                        // 并把真实 ID 交给已有课文页，保证上一课、下一课仍属于原课程。
                        LessonView(lessonId: row.id, courseId: row.courseId,
                                   courseTitle: "课程", service: service)
                    } label: {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(row.title).fontWeight(.semibold)
                            Text(row.statusText)
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        }
                        // 不限制标题行数；长标题和辅助大字号都可以把列表行撑高。
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize, alignment: .leading)
                        .padding(.vertical, Tokens.Spacing.xs)
                    }
                    .listRowBackground(Tokens.Colors.card)
                    .accessibilityIdentifier("learningHistory.lesson.\(row.id)")
                }
                if let message = presentation.emptyMessage {
                    AppStateView.empty(
                        symbol: "clock.arrow.circlepath",
                        title: "暂无阅读记录",
                        message: message,
                        actionTitle: "选择课文",
                        actionIdentifier: "learningHistory.chooseLesson",
                        inCard: false,
                        action: showAllCourses
                    )
                    .accessibilityIdentifier("learningHistory.empty")
                    .listRowBackground(Tokens.Colors.card)
                }
            } header: {
                Text("本机最近打开的课文")
            } footer: {
                // 状态来自打开正文时的快照，不能让用户误以为这是跨设备实时学习进度。
                Text("仅记录此账号在本机最近打开的 100 篇课文，最近在前。状态为打开时的快照。")
            }

            Section("各功能记录") {
                // ChatView 自带导航栈，交给根视图切换现有 Tab，保留会话及未确认的消息。
                Button(action: showChatHistory) {
                    HStack {
                        Label("聊天记录", systemImage: "bubble.left.and.bubble.right")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.plain)
                .listRowBackground(Tokens.Colors.card)
                .accessibilityIdentifier("learningHistory.chat")
                ForEach(AppNavigationEntry.learningHistoryEntries) { entry in
                    NavigationLink(value: entry.route) {
                        Label(entry.title, systemImage: entry.symbol)
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .listRowBackground(Tokens.Colors.card)
                    .accessibilityIdentifier("learningHistory.\(entry.id)")
                }
            }
        }
        // 复用现有 Speaker 列表形态和明暗颜色；不引入独立导航栈或额外的列表缓存。
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("学习历史")
        .navigationBarTitleDisplayMode(.inline)
    }
}

import SwiftUI

/// 使用学习页已有的 NavigationStack；此处不创建新的 Tab 或第二层导航栈。
@MainActor
struct SpeakingTasksView: View {
    @StateObject private var model: SpeakingTasksModel

    init(service: SpeakingTasksService) {
        _model = StateObject(wrappedValue: SpeakingTasksModel(service: service))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                Text("选择一个场景，练习表达后记录本次自评与复盘。")
                // 历史接口最多返回 100 条，不能把这个窗口内的次数称为终身累计次数。
                Text("完成次数按已加载的历史记录统计，可查看最近 100 条记录。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                NavigationLink {
                    SpeakingTaskHistoryView(model: model)
                } label: {
                    Label("完成历史", systemImage: "clock.arrow.circlepath")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                if let message = model.tasksError { errorNotice(message) }
                if let message = model.historyError { errorNotice(message) }
                if model.isLoading || model.isLoadingHistory { ProgressView("正在读取口语任务与完成记录…") }
                if model.hasLoadedTasks && model.tasks.isEmpty {
                    Text("暂无口语任务").accessibilityIdentifier("speakingTasks.empty")
                }
                ForEach(model.categories) { category in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                        Text(category.name)
                            .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                        ForEach(category.tasks) { row in
                            NavigationLink {
                                SpeakingTaskDetailView(model: model.detail(for: row.task), store: model)
                            } label: {
                                HStack(alignment: .top, spacing: Tokens.Spacing.sm) {
                                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                                        Text(row.task.title).fontWeight(.semibold)
                                        Text(row.task.scenario).lineLimit(3)
                                        Text(row.completionText)
                                        Text(row.ratingText)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "chevron.right").accessibilityHidden(true)
                                }
                                .padding(Tokens.Spacing.lg)
                                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("speakingTasks.task.\(row.id)")
                        }
                    }
                }
            }
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("口语任务")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
    }

    private func errorNotice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(message)
            Button("重试加载") { Task { await model.refresh() } }
                .disabled(model.isLoading || model.isLoadingHistory)
        }
    }
}

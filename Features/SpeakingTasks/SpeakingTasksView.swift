import SwiftUI

/// 复用聊天页或聚合入口已有的 NavigationStack；任务和历史服务保持原样，不新增 Tab。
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
                    .foregroundStyle(Tokens.Colors.textTertiary)
                NavigationLink {
                    SpeakingTaskHistoryView(model: model)
                } label: {
                    Label("完成历史", systemImage: "clock.arrow.circlepath")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                if let message = model.tasksError { errorNotice(message) }
                if let message = model.historyError { errorNotice(message) }
                if model.isLoading || model.isLoadingHistory {
                    AppStateView.loading(
                        message: "正在读取口语任务与完成记录…",
                        compact: !model.tasks.isEmpty
                    )
                }
                if model.hasLoadedTasks && model.tasks.isEmpty {
                    AppStateView.empty(
                        symbol: "mic",
                        title: "暂无口语任务",
                        message: "当前还没有可用的口语练习场景，请稍后下拉刷新。"
                    )
                    .accessibilityIdentifier("speakingTasks.empty")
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
                                // 与语法入口共享信息卡外壳，任务内容和完成次数仍直接展示原模型数据。
                                .speakerCard()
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
        AppStateView.error(
            title: "口语任务加载失败",
            message: message,
            actionTitle: "重试加载",
            isRetrying: model.isLoading || model.isLoadingHistory,
            compact: !model.tasks.isEmpty
        ) {
            Task { await model.refresh() }
        }
    }
}

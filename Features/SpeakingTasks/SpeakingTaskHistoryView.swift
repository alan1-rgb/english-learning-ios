import SwiftUI

/// 从同一份账号历史筛选任务记录，详情和全局历史因此采用相同的时间倒序和自评口径。
@MainActor
struct SpeakingTaskHistoryView: View {
    @ObservedObject var model: SpeakingTasksModel
    var taskId: String? = nil

    private var records: [SpeakingTaskCompletion] {
        guard let taskId = taskId else { return model.history }
        return model.history.filter { $0.taskId == taskId }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                Text("自评由你本人填写，用于回顾每次口语练习。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
                if model.isLoadingHistory { ProgressView("正在读取完成历史…") }
                if let message = model.historyError {
                    Text(message)
                    Button("重试加载") { Task { await model.refreshHistory() } }
                        .disabled(model.isLoadingHistory)
                }
                if model.hasLoadedHistory && records.isEmpty {
                    Text("暂无完成记录").accessibilityIdentifier("speakingTasks.history.empty")
                }
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        // 展示完成时的标题，即使模板后来改名或已不在列表，也保留历史原貌。
                        Text(record.title).fontWeight(.semibold)
                        Text("自评：\(record.selfRating)/5")
                        Text(record.reflectionText).textSelection(.enabled)
                        if let date = record.date {
                            Text(date, format: .dateTime.year().month().day().hour().minute().second())
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        } else {
                            Text(record.createdAt).foregroundStyle(Tokens.Colors.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Tokens.Spacing.lg)
                    .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                    .accessibilityIdentifier("speakingTasks.completion.\(record.id)")
                }
            }
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle(taskId == nil ? "完成历史" : "本任务历史")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refreshHistory() }
        .task { await model.refreshHistory() }
    }
}

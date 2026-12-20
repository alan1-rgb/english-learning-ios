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
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                Text(taskId == nil
                    ? "自评由你本人填写，用于回顾每次口语练习；列表展示最近 100 条完成记录。"
                    : "自评由你本人填写，用于回顾每次口语练习。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)

                if model.isLoadingHistory && records.isEmpty {
                    VStack(spacing: Tokens.Spacing.sm) {
                        ProgressView()
                            .tint(Tokens.Colors.primary)
                        Text("正在读取完成历史…")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 230)
                    .speakerCard()
                } else if model.isLoadingHistory {
                    ProgressView("正在更新完成历史…")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }

                if let message = model.historyError {
                    VStack(spacing: Tokens.Spacing.sm) {
                        Text(message)
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(Tokens.Colors.error)
                            .multilineTextAlignment(.center)
                        Button("重试加载") { Task { await model.refreshHistory() } }
                            .buttonStyle(.appSecondary)
                            .disabled(model.isLoadingHistory)
                    }
                    .frame(maxWidth: .infinity)
                    .speakerCard()
                }

                if model.hasLoadedHistory && records.isEmpty && model.historyError == nil {
                    VStack(spacing: Tokens.Spacing.sm) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Tokens.Colors.primary)
                            .frame(width: 60, height: 60)
                            .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: 20))
                            .accessibilityHidden(true)
                        Text("暂无完成记录")
                            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .accessibilityIdentifier("speakingTasks.history.empty")
                        Text("完成任意口语任务并保存自评后，记录会显示在这里。")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 230)
                    .speakerCard()
                }

                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        HStack(alignment: .top, spacing: Tokens.Spacing.xs) {
                            // 展示完成时的标题，即使模板后来改名或已不在列表，也保留历史原貌。
                            Text(record.title)
                                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                                .foregroundStyle(Tokens.Colors.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Text("自评：\(record.selfRating)/5")
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .medium)
                                .foregroundStyle(Tokens.Colors.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Tokens.Colors.surfaceBlue, in: Capsule())
                        }

                        Text(record.reflectionText)
                            .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .textSelection(.enabled)

                        if let date = record.date {
                            Text(date, format: .dateTime.year().month().day().hour().minute().second())
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                .foregroundStyle(Tokens.Colors.textTertiary)
                        } else {
                            Text(record.createdAt)
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                .foregroundStyle(Tokens.Colors.textTertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .speakerCard()
                    .accessibilityIdentifier("speakingTasks.completion.\(record.id)")
                }
            }
            // 对齐列表页滚动容器留白：上 8 / 左右 16 / 下 14。
            .padding(.top, Tokens.Spacing.xs)
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.bottom, 14)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle(taskId == nil ? "完成历史" : "本任务历史")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refreshHistory() }
        .task { await model.refreshHistory() }
    }
}

import SwiftUI

/// 从同一份账号历史筛选任务记录，详情和全局历史因此采用相同的时间倒序和自评口径。
@MainActor
struct SpeakingTaskHistoryView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: SpeakingTasksModel
    var taskId: String? = nil

    private var records: [SpeakingTaskCompletion] {
        guard let taskId = taskId else { return model.history }
        return model.history.filter { $0.taskId == taskId }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                // 说明文案按入口区分：全局历史明确告知接口最多返回最近 100 条，单任务历史聚焦当前任务复盘。
                Text(taskId == nil
                    ? "自评由你本人填写，用于回顾每次口语练习；列表展示最近 100 条完成记录。"
                    : "自评由你本人填写，用于回顾每次口语练习。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)

                // 加载态复用全站统一 AppStateView：首次空白时展示标准 230pt 卡片，已有记录刷新时切换为紧凑形态避免挤占列表。
                if model.isLoadingHistory {
                    AppStateView.loading(
                        message: records.isEmpty ? "正在读取完成历史…" : "正在更新完成历史…",
                        compact: !records.isEmpty
                    )
                    .glassStateCard()
                }

                // 错误态复用全站统一 AppStateView.error：保留重试加载动作，并在重试请求进行时禁用按钮防止重复提交。
                if let message = model.historyError {
                    AppStateView.error(
                        title: "完成历史加载失败",
                        message: message,
                        actionTitle: "重试加载",
                        isRetrying: model.isLoadingHistory,
                        compact: !records.isEmpty
                    ) {
                        Task { await model.refreshHistory() }
                    }
                    .glassStateCard()
                }

                // 仅在加载完成、列表为空且未出错时显示空状态卡片，避免接口报错时与错误卡片重叠展示。
                if model.hasLoadedHistory && records.isEmpty && model.historyError == nil {
                    AppStateView.empty(
                        symbol: "clock.arrow.circlepath",
                        title: "暂无完成记录",
                        message: "完成任意口语任务并保存自评后，记录会显示在这里。"
                    )
                    .glassStateCard()
                    .accessibilityIdentifier("speakingTasks.history.empty")
                }

                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        HStack(alignment: .top, spacing: Tokens.Spacing.xs) {
                            // 展示完成时的标题，即使模板后来改名或已不在列表，也保留历史原貌。
                            Text(record.title)
                                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                                .foregroundStyle(palette.textPrimary.color)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Text("自评：\(record.selfRating)/5")
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .medium)
                                .foregroundStyle(palette.accentText.color)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(palette.surfaceBlue.color, in: Capsule())
                        }

                        Text(record.reflectionText)
                            .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                            .foregroundStyle(palette.textPrimary.color)
                            .textSelection(.enabled)

                        if let date = record.date {
                            // 时间戳统一使用小号 caption 字体和三级文字色，与 P7 卡片层级及 P11 色彩体系保持一致。
                            Text(date, format: .dateTime.year().month().day().hour().minute().second())
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                .foregroundStyle(palette.textSecondary.color)
                        } else {
                            Text(record.createdAt)
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                .foregroundStyle(palette.textSecondary.color)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassCard()
                    .accessibilityIdentifier("speakingTasks.completion.\(record.id)")
                }
            }
            // 对齐列表页滚动容器留白：上 8 / 左右 16 / 下 14。
            .padding(.top, Tokens.Spacing.xs)
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.bottom, 14)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle(taskId == nil ? "完成历史" : "本任务历史")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refreshHistory() }
        .task { await model.refreshHistory() }
    }
}

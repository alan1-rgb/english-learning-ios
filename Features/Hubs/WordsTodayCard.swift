import SwiftUI

/// 单词 hub 只展示已有今日模型的快照；刷新摘要不会重建或清空 StudyModel 中正在学习的卡片。
/// 首页与这里观察同一个模型，因此额度、到期数量和失败后保留的旧数据都有一致的含义。
@MainActor
struct WordsTodayCard: View {
    @ObservedObject var model: TodayModel

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text("今日计划")
                .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
            if let queue = model.queue {
                Text("今日新词：\(queue.newWordsUsed) / \(queue.dailyNewLimit)")
                    .monospacedDigit()
                // dueCountText 已处理接口最多返回 100 项的边界，不能将上限误写成精确总数。
                Text("到期复习：\(model.dueCountText)")
                    .monospacedDigit()
                Text("\(queue.localDate) · \(queue.timezone)")
                if !queue.schedulingEnabled {
                    Text("自动调度尚未开启，可先查看计划和浏览词条。")
                }
                if queue.items.isEmpty {
                    Text("当前没有待学词，可以选择词书或稍后回来复习。")
                }
            } else if model.errorMessage == nil && !model.isLoading {
                Text("今日计划尚未读取。")
            }
            if model.isLoading {
                ProgressView("正在读取今日计划…")
            }
            if let message = model.errorMessage {
                // 刷新失败时仍显示上次成功的快照，同时明确提示错误，避免把失败当成零进度。
                Text(message)
                    .accessibilityIdentifier("hub.words.today.error")
            }
            Button(model.errorMessage == nil ? "刷新今日计划" : "重试今日计划") {
                Task { await model.refresh() }
            }
            .buttonStyle(.appSecondary)
            .disabled(model.isLoading)
        }
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("hub.words.today")
    }
}

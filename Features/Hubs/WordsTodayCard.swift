import SwiftUI

/// 单词中心顶部的“今日学习”主卡片：只展示已有今日模型的快照，
/// 刷新摘要不会重建或清空 StudyModel 中正在学习的卡片。
/// 布局按原型采用浅蓝卡片、双指标、进度条与全宽主按钮，配色全部取自 Speaker 设计令牌。
@MainActor
struct WordsTodayCard: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: TodayModel
    /// 点击“开始今日学习”时由外层传入的跳转动作（打开共享队列的今日闪卡）。
    var onStartStudy: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            // 标题行：左侧为原型要求的“今日学习”，右侧保留手动刷新图标按钮，避免占用纵向空间。
            HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                Text("今日学习")
                    .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
                    .foregroundStyle(palette.textPrimary.color)
                Spacer(minLength: Tokens.Spacing.xs)
                if let queue = model.queue {
                    Text(queue.localDate)
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .foregroundStyle(palette.textSecondary.color)
                        .monospacedDigit()
                }
                Button {
                    Task { await model.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.accentText.color)
                .disabled(model.isLoading)
                .accessibilityLabel("刷新今日计划")
                .accessibilityIdentifier("hub.words.today.refresh")
            }

            if let queue = model.queue {
                // 并排双指标：大字号下如果横向放不下，自动切换为上下排列，避免数字被裁切。
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: Tokens.Spacing.xl) {
                        newWordsMetric(queue)
                        dueWordsMetric
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        newWordsMetric(queue)
                        dueWordsMetric
                    }
                }

                // 每日新词额度可能为 0；分母至少取 1 防止除以 0，展示文案仍忠实显示服务端数字。
                ProgressView(
                    value: Double(min(queue.newWordsUsed, queue.dailyNewLimit)),
                    total: Double(max(1, queue.dailyNewLimit))
                )
                .tint(palette.accentText.color)
                .accessibilityLabel("今日新词进度")
                .accessibilityValue("\(queue.newWordsUsed) / \(queue.dailyNewLimit)")

                if !queue.schedulingEnabled {
                    Text("自动调度尚未开启，可先查看计划和浏览词条。")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }
                if queue.items.isEmpty {
                    Text("当前没有待学词，可以选择词书或稍后回来复习。")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }
            } else if model.errorMessage == nil && !model.isLoading {
                Text("今日计划尚未读取。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
            }

            if model.isLoading {
                ProgressView("正在读取今日计划…")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }

            if let message = model.errorMessage {
                // 刷新失败时保留上次成功的快照，同时明确提示错误并提供重试按钮，避免把失败当成零进度。
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text(message)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.error.color)
                        .accessibilityIdentifier("hub.words.today.error")
                    Button("重试今日计划") {
                        Task { await model.refresh() }
                    }
                    .buttonStyle(.appSecondary)
                    .disabled(model.isLoading)
                }
            }

            // 原型主操作按钮：全宽蓝色主按钮，点击直接进入今日闪卡学习。
            Button(action: onStartStudy) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text("开始今日学习")
                    Image(systemName: "arrow.right")
                }
            }
            .buttonStyle(.appPrimary)
            .accessibilityIdentifier("hub.words.flashcards")
        }
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Tokens.Spacing.md)
        // 使用 Speaker 的浅蓝/深蓝语义表面色，不硬编码原型中的渐变色。
        .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .accessibilityIdentifier("hub.words.today")
    }

    /// 左侧指标：已学新词数量与每日上限。
    private func newWordsMetric(_ queue: StudyQueue) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text("已学新词")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
            Text("\(queue.newWordsUsed) / \(queue.dailyNewLimit)")
                .designFont(Tokens.Typography.titleLarge.size, relativeTo: .title2, weight: .bold)
                .foregroundStyle(palette.accentText.color)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    /// 右侧指标：待复习词数（dueCountText 已处理接口上限 100 项的边界，如 100+）。
    private var dueWordsMetric: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text("待复习")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
            Text("\(model.dueCountText) 词")
                .designFont(Tokens.Typography.titleLarge.size, relativeTo: .title2, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

import SwiftUI

/// 详情展示模板原文，完成表单只收集本人自评和复盘，不进行录音或自动评分。
/// 视觉上按“任务信息 / 参考句型 / 自评与复盘”三块 Speaker 灰卡组织，业务逻辑与校验完全不变。
@MainActor
struct SpeakingTaskDetailView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: SpeakingTaskDetailModel
    @ObservedObject var store: SpeakingTasksModel
    /// 可选回调：由外部对话入口传入，用于把首条参考句型带入聊天输入框。
    var onStartChat: ((String) -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                taskInfoCard

                SpeakingTaskPatternsView(patterns: model.task.patterns, service: model.service.ttsService)

                if let onStartChat = onStartChat,
                   let primaryPattern = SpeakingTaskCardPresentation.firstNonEmptyPattern(in: model.task.patterns) {
                    Button {
                        onStartChat(primaryPattern)
                    } label: {
                        HStack(spacing: Tokens.Spacing.xs) {
                            Text("带参考回答去对话")
                            Image(systemName: "arrow.right")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.appSecondary)
                    .accessibilityIdentifier("speakingTasks.detail.startChat")
                }

                completionForm

                if let notice = model.notice {
                    Text(notice)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .medium)
                        .foregroundStyle(palette.success.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .speakerCard()
                        .accessibilityIdentifier("speakingTasks.detail.notice")
                }
                if let message = model.errorMessage {
                    Text(message)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .medium)
                        .foregroundStyle(palette.error.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .speakerCard()
                        .accessibilityIdentifier("speakingTasks.detail.error")
                }
                if model.isLoading {
                    ProgressView("正在刷新任务…")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }

                Button {
                    Task { await model.refresh() }
                } label: {
                    Text(model.requiresRefresh ? "重新加载任务" : "刷新任务")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.appSecondary)
                .disabled(!model.canRefresh)

                NavigationLink {
                    SpeakingTaskHistoryView(model: store, taskId: model.task.id)
                } label: {
                    HStack(spacing: Tokens.Spacing.sm) {
                        Label("本任务历史", systemImage: "clock.arrow.circlepath")
                            .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .medium)
                            .foregroundStyle(palette.accentText.color)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.textSecondary.color)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize, alignment: .leading)
                    .speakerCard()
                }
                .buttonStyle(.plain)
            }
            .padding(.top, Tokens.Spacing.xs)
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.bottom, Tokens.Spacing.lg)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle("口语任务详情")
        .navigationBarTitleDisplayMode(.inline)
        // 进入详情时刷新同一任务。待确认提交会由模型拒绝刷新，原始请求不会被新模板改写。
        .task { await model.refresh() }
    }

    /// 顶部任务信息卡：汇总标题、分类、场景和练习目标。
    private var taskInfoCard: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(model.task.category)
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .medium)
                .foregroundStyle(palette.accentText.color)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(palette.surfaceBlue.color, in: Capsule())

            Text(model.task.title)
                .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)

            section("场景", text: model.task.scenario)

            Rectangle()
                .fill(palette.border.color)
                .frame(height: 1)

            section("目标", text: model.task.goal)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    /// 本次自评与复盘表单卡：保持原有 1…5 自评、UTF-16 2000 字提醒与幂等提交逻辑不变。
    private var completionForm: some View {
        let isOverLimit = model.reflectionLength > 2_000

        return VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text("本次自评（1 = 需要帮助，5 = 独立流畅完成）")
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                .foregroundStyle(palette.textPrimary.color)

            Picker("本次自评", selection: Binding(get: { model.selfRating }, set: model.updateRating)) {
                // 与 Web 一样只显示数字；不擅自为 2、3、4 编造等级解释。
                ForEach(1...5, id: \.self) { rating in Text(String(rating)).tag(rating) }
            }
            .pickerStyle(.segmented)
            .disabled(!model.canEdit)
            .accessibilityIdentifier("speakingTasks.rating")

            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                HStack {
                    Text("复盘笔记")
                        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .medium)
                    Spacer(minLength: 0)
                    Text("\(model.reflectionLength) / 2000")
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .foregroundStyle(isOverLimit ? palette.error.color : palette.textSecondary.color)
                        .monospacedDigit()
                }

                TextEditor(text: Binding(get: { model.reflection }, set: model.updateReflection))
                    .frame(minHeight: 140)
                    .padding(Tokens.Spacing.xs)
                    .scrollContentBackground(.hidden)
                    .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                    .overlay(
                        RoundedRectangle(cornerRadius: Tokens.Radius.button)
                            .stroke(isOverLimit ? palette.error.color : palette.border.color, lineWidth: 1)
                    )
                    .disabled(!model.canEdit)
                    .accessibilityLabel("复盘笔记")
                    .accessibilityIdentifier("speakingTasks.reflection")

                if isOverLimit {
                    // 不截断粘贴的长文本，提示用户自己删减；emoji 可能占两个长度单位。
                    Text("复盘笔记超过 2000 字，请删减后保存（部分符号按两个字计）。")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.error.color)
                }
            }

            if model.hasPendingCompletion {
                Button {
                    Task { await model.retryPending() }
                } label: {
                    Text("重试保存本次完成记录")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(model.isSubmitting || model.isLoading)
            } else {
                Button {
                    Task { await model.submit() }
                } label: {
                    Text("完成并保存自评")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(!model.canSubmit)
                .accessibilityIdentifier("speakingTasks.submit")
            }

            if model.isSubmitting {
                ProgressView("正在保存本次口语练习…")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    private func section(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(title)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                .foregroundStyle(palette.textSecondary.color)
            Text(text)
                .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                .foregroundStyle(palette.textPrimary.color)
                .textSelection(.enabled)
        }
    }
}

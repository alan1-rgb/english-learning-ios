import SwiftUI

/// 详情展示模板原文，完成表单只收集本人自评和复盘，不进行录音或自动评分。
@MainActor
struct SpeakingTaskDetailView: View {
    @ObservedObject var model: SpeakingTaskDetailModel
    @ObservedObject var store: SpeakingTasksModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                Text(model.task.title)
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                Text(model.task.category).foregroundStyle(Tokens.Colors.textSecondary)
                section("场景", text: model.task.scenario)
                section("目标", text: model.task.goal)
                SpeakingTaskPatternsView(patterns: model.task.patterns, service: model.service.ttsService)
                completionForm
                if let notice = model.notice {
                    Text(notice).accessibilityIdentifier("speakingTasks.detail.notice")
                }
                if let message = model.errorMessage {
                    Text(message).accessibilityIdentifier("speakingTasks.detail.error")
                }
                if model.isLoading { ProgressView("正在刷新任务…") }
                Button(model.requiresRefresh ? "重新加载任务" : "刷新任务") {
                    Task { await model.refresh() }
                }
                .disabled(!model.canRefresh)
                NavigationLink {
                    SpeakingTaskHistoryView(model: store, taskId: model.task.id)
                } label: {
                    Label("本任务历史", systemImage: "clock.arrow.circlepath")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
            }
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("口语任务详情")
        .navigationBarTitleDisplayMode(.inline)
        // 进入详情时刷新同一任务。待确认提交会由模型拒绝刷新，原始请求不会被新模板改写。
        .task { await model.refresh() }
    }

    private var completionForm: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text("本次自评（1 = 需要帮助，5 = 独立流畅完成）")
                .fontWeight(.semibold)
            Picker("本次自评", selection: Binding(get: { model.selfRating }, set: model.updateRating)) {
                // 与 Web 一样只显示数字；不擅自为 2、3、4 编造等级解释。
                ForEach(1...5, id: \.self) { rating in Text(String(rating)).tag(rating) }
            }
            .pickerStyle(.segmented)
            .disabled(!model.canEdit)
            .accessibilityIdentifier("speakingTasks.rating")
            Text("复盘笔记")
            TextEditor(text: Binding(get: { model.reflection }, set: model.updateReflection))
                .frame(minHeight: 140)
                .padding(Tokens.Spacing.xs)
                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).stroke(Tokens.Colors.textTertiary))
                .disabled(!model.canEdit)
                .accessibilityLabel("复盘笔记")
                .accessibilityIdentifier("speakingTasks.reflection")
            Text("\(model.reflectionLength) / 2000")
                .foregroundStyle(Tokens.Colors.textSecondary)
                .monospacedDigit()
            if model.reflectionLength > 2_000 {
                // 不截断粘贴的长文本，提示用户自己删减；emoji 可能占两个长度单位。
                Text("复盘笔记超过 2000 字，请删减后保存（部分符号按两个字计）。")
            }
            if model.hasPendingCompletion {
                Button("重试保存本次完成记录") { Task { await model.retryPending() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isSubmitting || model.isLoading)
            } else {
                Button("完成并保存自评") { Task { await model.submit() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSubmit)
                    .accessibilityIdentifier("speakingTasks.submit")
            }
            if model.isSubmitting { ProgressView("正在保存本次口语练习…") }
        }
    }

    private func section(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(title).fontWeight(.semibold)
            Text(text).textSelection(.enabled)
        }
    }
}

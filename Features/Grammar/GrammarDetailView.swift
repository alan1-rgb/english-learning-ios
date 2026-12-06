import SwiftUI

@MainActor
struct GrammarDetailView: View {
    @StateObject private var model: GrammarDetailModel
    let onAttemptSaved: () async -> Void

    init(pointId: String, service: GrammarService, onAttemptSaved: @escaping () async -> Void) {
        _model = StateObject(wrappedValue: GrammarDetailModel(pointId: pointId, service: service))
        self.onAttemptSaved = onAttemptSaved
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                if let notice = model.notice {
                    Text(notice).accessibilityIdentifier("grammar.detail.notice")
                }
                if let message = model.errorMessage {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        Text(message)
                        if model.pendingExerciseId != nil {
                            Button("确认上次提交") {
                                Task {
                                    if await model.retryPending() { await onAttemptSaved() }
                                }
                            }
                            .disabled(model.submittingId != nil || model.isLoading)
                        } else {
                            Button("重试加载") { Task { await model.refresh() } }
                                .disabled(!model.canRefresh)
                        }
                    }
                    .accessibilityIdentifier("grammar.detail.error")
                }
                if model.isLoading { ProgressView("正在读取语法详情…") }
                if model.pendingExerciseId != nil {
                    Text("本次答案确认前暂不能修改或再次作答，以免重复记录成绩。")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                if let point = model.point {
                    Text(point.category).foregroundStyle(Tokens.Colors.textSecondary)
                    Text(point.title)
                        .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                    contentSection("讲解") { Text(point.explanation ?? "暂无讲解") }
                    contentSection("例句") {
                        if point.examples.isEmpty { Text("暂无例句") }
                        // 例句没有服务端 ID，按数组位置标识，同样的句子出现两次也能完整显示。
                        ForEach(Array(point.examples.enumerated()), id: \.offset) { _, example in
                            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                                Text(example.text)
                                Text(example.translation ?? "暂无译文")
                                    .foregroundStyle(Tokens.Colors.textSecondary)
                            }
                        }
                    }
                    contentSection("易错点") { Text(point.commonMistakes ?? "暂无易错点") }
                    Text("练习")
                        .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                    if point.exercises.isEmpty { Text("暂无练习") }
                    ForEach(point.exercises) { exercise in
                        GrammarExerciseView(model: model, exercise: exercise, onAttemptSaved: onAttemptSaved)
                    }
                }
            }
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("语法详情")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.loadIfNeeded() }
    }

    /// 长讲解保持自然换行与文字选择；不把服务端字符串当作 HTML 或自行缩略。
    private func contentSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text(title).fontWeight(.semibold)
            content().textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

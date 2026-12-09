import SwiftUI

/// 详解仅负责 sheet 内的展示；Tab 打开时由原模型启动流，滚动和视图刷新不会另发请求。
@MainActor
struct LessonExplanationView: View {
    @ObservedObject var model: LessonExplanationModel

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                Text("AI 生成仅供参考")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .padding(.horizontal, Tokens.Spacing.lg)
                ScrollView {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                        if model.isGenerating {
                            ProgressView("正在生成讲解…")
                        }
                        if !model.preview.isEmpty {
                            // 沿用原模型解析出的流式预览；完整 result 到达后再切换为三段最终内容。
                            Text(model.isGenerating ? "生成中预览，内容尚未校验" : "未完成的预览，内容尚未校验")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            Text(verbatim: model.preview)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("lesson.explanation.preview")
                        }
                        if let content = model.content {
                            if let explanation = content.explanation {
                                // 三块结构和数组顺序保持不变，不把服务端文本解释成 HTML 或链接。
                                LearningContentSection("句法结构") { Text(verbatim: explanation.structure) }
                                LearningContentSection("关键语法点") { points(explanation.grammarPoints) }
                                LearningContentSection("易错点") { points(explanation.pitfalls) }
                            } else {
                                Text(verbatim: content.message)
                            }
                        }
                        if let error = model.errorMessage {
                            Text(verbatim: error).foregroundStyle(Tokens.Colors.error)
                                .accessibilityIdentifier("lesson.explanation.error")
                        }
                        if !model.isGenerating, model.errorMessage != nil || model.content?.status != "ready" {
                            Button("重试生成") { model.retry() }
                                .buttonStyle(.appSecondary)
                                .accessibilityIdentifier("lesson.explanation.retry")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Tokens.Spacing.lg)
                }
            }
            .padding(.top, Tokens.Spacing.xs)
            .background(Tokens.Colors.background)
            .navigationTitle("详解")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { model.close() }
                        .accessibilityIdentifier("lesson.explanation.close")
                }
            }
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .accessibilityIdentifier("lesson.explanation.panel")
    }

    private func points(_ values: [String]) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            // 数组位置是展示身份，相同文字的两个条目也不能被 SwiftUI 合并丢失。
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text(verbatim: "• \(value)").fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

import SwiftUI

/// 一个入口和一个内嵌结果区；只在点击本句“详解”后请求，不因滚动或播放自动触发 AI。
@MainActor
struct LessonExplanationView: View {
    @ObservedObject var model: LessonExplanationModel
    let target: LessonExplanationTarget
    let onWillOpen: () -> Void

    private var isExpanded: Bool { model.target == target }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Button {
                if isExpanded { model.close() }
                else { onWillOpen(); model.open(target) }
            } label: {
                Label("详解", systemImage: "text.book.closed")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .accessibilityLabel("第 \(target.sentenceIndex + 1) 句详解")
            .accessibilityValue(isExpanded ? "已展开" : "已收起")
            .accessibilityIdentifier("lesson.explanation.open.\(target.sentenceIndex)")

            if isExpanded {
                LearningContentSection("讲解") {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                        Text("AI 生成，仅供参考")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                        if model.isGenerating {
                            ProgressView("正在读取缓存或生成中文讲解…")
                            if model.preview.isEmpty {
                                Text("首次生成可能需要约 30 秒才开始显示内容，请稍候。")
                                    .foregroundStyle(Tokens.Colors.textTertiary)
                            }
                        }
                        if !model.preview.isEmpty {
                            Text(model.isGenerating ? "生成中预览，内容尚未校验" : "未完成的预览，内容尚未校验")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            Text(model.preview)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("lesson.explanation.preview")
                        }
                        if let content = model.content {
                            Text(content.message + (content.cached ? "（已使用缓存，没有重复调用）" : ""))
                            if let explanation = content.explanation {
                                // 与 Web 相同的三块结构，按数组原顺序展示，不把 AI 文本解释成 HTML。
                                LearningContentSection("句法结构") { Text(explanation.structure) }
                                LearningContentSection("关键语法点") { points(explanation.grammarPoints) }
                                LearningContentSection("易错点") { points(explanation.pitfalls) }
                            }
                        }
                        if let error = model.errorMessage {
                            Text(error).foregroundStyle(Tokens.Colors.error)
                                .accessibilityIdentifier("lesson.explanation.error")
                        }
                        if !model.isGenerating, model.errorMessage != nil || model.content?.status != "ready" {
                            Button("重试生成") { model.retry() }
                                .buttonStyle(.appSecondary)
                                .accessibilityIdentifier("lesson.explanation.retry")
                        }
                        Button("收起讲解") { model.close() }
                            .accessibilityIdentifier("lesson.explanation.close")
                    }
                }
                .accessibilityIdentifier("lesson.explanation.content.\(target.sentenceIndex)")
            }
        }
    }

    private func points(_ values: [String]) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            // 数组位置是展示身份，相同文字的两个条目也不能被 SwiftUI 合并丢失。
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Text("• \(value)").fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

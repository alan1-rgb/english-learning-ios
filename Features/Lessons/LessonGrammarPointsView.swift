import SwiftUI

/// 课文内直接列出关联语法点，点击后沿用课文已有的 NavigationStack 打开语法详情。
/// “只读”针对关联关系；详情页原有的讲解、例句和练习仍由 GrammarDetailView 提供。
@MainActor
struct LessonGrammarPointsView: View {
    @StateObject private var model: LessonGrammarPointsModel

    init(lessonId: String, service: LessonsService) {
        _model = StateObject(wrappedValue: LessonGrammarPointsModel(lessonId: lessonId, service: service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            if model.showsEntry {
                Text("关联语法点")
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                    .accessibilityIdentifier("lesson.grammarPoints")
                ForEach(model.points) { point in
                    // 课文列表没有个人成绩，因此详情提交后无需刷新成绩汇总。
                    // 类别文字改用 textTertiary，解决浅色外观下 textSecondary 过淡难读的问题。
                    GrammarPointLink(point: point, service: model.grammarService) {
                        Text(point.category).foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
            }
            if model.isLoading { ProgressView("正在读取关联语法点…") }
            if let message = model.errorMessage {
                // 错误文案改用 textTertiary，保持清晰可读。
                Text(message).foregroundStyle(Tokens.Colors.textTertiary)
                Button("重试加载关联语法点") { Task { await model.refresh() } }
                    .disabled(model.isLoading)
                    .accessibilityIdentifier("lesson.grammarPoints.retry")
            }
        }
        // 与课文正文相同，允许短暂切 Tab 后读取完成，避免取消与重新进入时错过加载。
        // 外层课文页以 lessonId 重建，所以慢响应只会更新所属课文的模型。
        .onAppear { Task { await model.refresh() } }
    }
}

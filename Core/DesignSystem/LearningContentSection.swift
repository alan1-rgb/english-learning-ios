import SwiftUI

/// 语法详情与课文讲解共用的小标题和正文容器：标题加粗，正文可选择复制并自然换行。
/// 间距来自现有 Speaker 令牌，不引入独立详解页或未经核对的 Figma 样式。
struct LearningContentSection<Content: View>: View {
    let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text(title).fontWeight(.semibold)
            content.textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

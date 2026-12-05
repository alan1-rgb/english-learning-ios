import SwiftUI

/// 六个模块共享同一种占位排版。这里只显示标题和说明，不请求接口或制造假业务数据。
struct PlaceholderPage: View {
    let title: String
    let message: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                Text(title)
                    .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .bold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Tokens.Spacing.lg)
        }
        // ScrollView 允许大字号下继续滚动；背景覆盖安全区，不改变正文的安全区布局。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tokens.Colors.background.ignoresSafeArea())
    }
}

import SwiftUI

/// 首页入口与 hub 内入口共用同一种 Speaker 卡片，只负责展示，不在组件里决定跳转方式。
/// 标题和说明使用垂直排版，让辅助大字号可以自然换行，而不是被固定卡片高度截断。
struct HubCard: View {
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        HStack(spacing: Tokens.Spacing.md) {
            Image(systemName: symbol)
                .foregroundStyle(Tokens.Colors.primary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text(title)
                    .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .semibold)
                Text(subtitle)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .foregroundStyle(Tokens.Colors.primary)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
        .speakerCard()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

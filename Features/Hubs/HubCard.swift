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

/// 单词中心分组卡片内的单行入口：左侧 40×40 浅蓝圆角图标块，中间标题与副文案，右侧箭头。
/// 与独立 HubCard 不同，本组件自身不带外框，由外层分组卡片统一包裹并在行间绘制分隔线。
struct HubGroupRow: View {
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            // 统一使用 Speaker 的浅蓝表面与主色图标，不复制原型里的多彩色块。
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Tokens.Colors.primary)
                .frame(width: 40, height: 40)
                .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text(title)
                    .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                Text(subtitle)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Tokens.Colors.textTertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.vertical, Tokens.Spacing.sm)
        // 最小高度 60pt 贴合原型行高，同时允许大字号自然撑高不被截断。
        .frame(minHeight: 60)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

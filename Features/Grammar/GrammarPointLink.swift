import SwiftUI

/// 语法目录和课文关联列表共用同一种行布局与详情导航，避免两个入口的跳转行为逐渐分叉。
/// 调用方只需传入补充信息（如个人成绩或分类）；标题、箭头和目标详情页在这里集中维护。
@MainActor
struct GrammarPointLink<Content: View>: View {
    let point: GrammarPointSummary
    let service: GrammarService
    var onAttemptSaved: () async -> Void = {}
    /// 默认 true，保持独立的 .glassCard() 外观，兼容课文页的关联语法点列表；
    /// 语法练习目录页传 false，让同组语法点共用外层玻璃，不在每一行重复绘制边光。
    var showsCardContainer: Bool = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationLink {
            GrammarDetailView(pointId: point.id, service: service, onAttemptSaved: onAttemptSaved)
        } label: {
            if showsCardContainer {
                rowContent
                    .glassCard()
                    // 玻璃背景本身不接收触摸，仍让整张卡的内距都可以点击。
                    .contentShape(Rectangle())
            } else {
                // 分组卡片内嵌模式：对齐原型 .item 最小行高 60pt 与左右 16pt 内边距。
                rowContent
                    .padding(.horizontal, Tokens.Spacing.md)
                    .padding(.vertical, Tokens.Spacing.sm)
                    .frame(minHeight: 60, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("grammar.point.\(point.id)")
    }

    /// 列表行公共主体：左侧标题加补充内容，右侧居中显示低干扰指示箭头。
    private var rowContent: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text(point.title)
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "chevron.right")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .accessibilityHidden(true)
        }
    }
}

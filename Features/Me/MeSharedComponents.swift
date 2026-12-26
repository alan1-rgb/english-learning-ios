import SwiftUI

/// “我的 / 学习历史 / 学习统计”三页共用的分段切换条。
/// 复刻原型的胶囊圆角槽布局，所有颜色严格取自 Speaker 设计令牌，不引入硬编码色值。
struct SpeakerSegmentedControl<Option: Identifiable & Hashable>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    let identifierPrefix: String
    let accessibilityLabelText: String

    var body: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    selection = option
                } label: {
                    Text(title(option))
                        .designFont(
                            Tokens.Typography.labelSmall.size,
                            relativeTo: .subheadline,
                            weight: isSelected ? .semibold : .regular
                        )
                        .foregroundStyle(isSelected ? palette.textPrimary.color : palette.textSecondary.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        // 按钮最小高度 38pt 加上外层上下各 3pt 内边距，使整条控件触控高度达到 44pt。
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .padding(.horizontal, Tokens.Spacing.xxs)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(palette.background.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .strokeBorder(palette.border.color, lineWidth: 1)
                                    )
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("\(identifierPrefix).\(option.id)")
            }
        }
        // 外层槽底使用灰色 card 表面，与生词本分段筛选条保持跨页视觉一致。
        .padding(3)
        .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabelText)
    }
}

/// 卡外分组标题：放在圆角分组卡片外部上方，明确区分不同功能板块。
struct SpeakerSectionHeader: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String

    var body: some View {
        Text(title)
            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
            .foregroundStyle(palette.textPrimary.color)
            .padding(.horizontal, Tokens.Spacing.xxs)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 图标块只是视觉元素，点击范围由整行提供。符号仍使用各入口传来的原名，
/// 只让背景尺寸、圆角和配色在“我的”、离线内容与练习入口之间保持一致。
struct SettingsListIcon: View {
    @Environment(\.appPalette) private var palette
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(palette.accentText.color)
            .frame(width: Tokens.CompactList.iconSize, height: Tokens.CompactList.iconSize)
            .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: Tokens.CompactList.iconRadius))
            .accessibilityHidden(true)
    }
}

extension View {
    /// 先给多行文字留出上下间距，最后才约束整行最小高度，避免给 52pt 再叠加内距。
    func settingsListRow() -> some View {
        padding(.horizontal, Tokens.CompactList.rowPadding)
            .padding(.vertical, Tokens.Spacing.xs)
            .frame(minHeight: Tokens.CompactList.minimumRowHeight)
    }
}

/// 分组卡片内的单行入口。副标题和辅助字号可以自然撑高整行，不裁掉文字。
struct SpeakerGroupRow: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    var subtitle: String? = nil
    let symbol: String

    var body: some View {
        HStack(spacing: Tokens.CompactList.iconSpacing) {
            SettingsListIcon(symbol: symbol)
                .uiLayoutProbe("settingsList.icon")

            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text(title)
                    .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                    .foregroundStyle(palette.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .foregroundStyle(palette.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .uiLayoutProbe("settingsList.text")

            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.textSecondary.color)
                .accessibilityHidden(true)
        }
        .settingsListRow()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// 分组卡片内的行间细分隔线：左侧缩进对齐文字起始位置（行内距 + 图标块 + 图文间距）。
struct SpeakerGroupDivider: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    var body: some View {
        Rectangle()
            .fill(palette.border.color)
            .frame(height: 1)
            .padding(.leading, Tokens.CompactList.textInset)
    }
}

/// 连续学习天数胶囊：复用 Speaker 浅蓝表面与主色文字，用于“我的”和“学习统计”概览卡片顶行。
struct SpeakerStreakPill: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let text: String

    var body: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            Image(systemName: "flame.fill")
                .font(.system(size: 14, weight: .semibold))
                .accessibilityHidden(true)
            Text(text)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                .monospacedDigit()
        }
        .foregroundStyle(palette.accentText.color)
        .padding(.horizontal, Tokens.Spacing.sm)
        .padding(.vertical, 6)
        .background(palette.surfaceBlue.color, in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// 居中空状态卡片：对齐原型 .empty 布局（60×60 圆角图标块 + 粗体标题 + 说明文字 + 可选操作按钮）。
struct SpeakerEmptyCard<ActionContent: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let symbol: String
    let title: String
    let message: String
    let messageIdentifier: String?
    @ViewBuilder let action: () -> ActionContent

    init(
        symbol: String,
        title: String,
        message: String,
        messageIdentifier: String? = nil,
        @ViewBuilder action: @escaping () -> ActionContent = { EmptyView() }
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.messageIdentifier = messageIdentifier
        self.action = action
    }

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(palette.accentText.color)
                .frame(width: 60, height: 60)
                .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .accessibilityHidden(true)

            Text(title)
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                .foregroundStyle(palette.textPrimary.color)
                .multilineTextAlignment(.center)

            Text(message)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(OptionalAccessibilityIdentifier(identifier: messageIdentifier))

            action()
                .padding(.top, Tokens.Spacing.xxs)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Tokens.Spacing.xl)
        .padding(.horizontal, Tokens.Spacing.md)
        .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }
}

/// 仅当传入标识符时才附加 accessibilityIdentifier，避免生成空字符串标识。
private struct OptionalAccessibilityIdentifier: ViewModifier {
    let identifier: String?

    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

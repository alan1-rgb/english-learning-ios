import SwiftUI

/// Speaker Input（41:424）的“外部标签 + 圆角输入区域”。
/// 以已测 Email 样例作为应用内共用几何，不声称 Password 等未测变体也有同样的数值。
/// 修饰器不接管输入绑定、焦点或提交动作，因此 TextField 和 SecureField 均可复用。
private struct AppInputStyle: ViewModifier {
    // 从所在页面读取主题，切换外观时不用重建按钮、输入框或卡片。
    @Environment(\.appPalette) private var palette
    let label: String
    @ScaledMetric(relativeTo: .body) private var lineHeight = Tokens.Typography.bodyTextLarge.lineHeight

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(label)
                .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption)
                .tracking(Tokens.Typography.labelSmall.letterSpacing)
                .foregroundStyle(palette.textPrimary.color)
                // 可见标签供视觉定位，输入控件本身携带名称，避免 VoiceOver 将同一字段重复朗读。
                .accessibilityHidden(true)
            content
                .textFieldStyle(.plain)
                .designFont(Tokens.Typography.bodyTextLarge.size, relativeTo: .body)
                .tracking(Tokens.Typography.bodyTextLarge.letterSpacing)
                .foregroundStyle(palette.textPrimary.color)
                // 24pt 文字区域 + 上下各 10pt 留白，对应已测 44pt 输入高度；多行时自然增长。
                .frame(minHeight: lineHeight)
                .padding(.horizontal, Tokens.Spacing.md)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(palette.inputSurface.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                .overlay {
                    // Email Enabled 实测为 1pt Center；保留 stroke，不与按钮的 Inside 描边混用。
                    RoundedRectangle(cornerRadius: Tokens.Radius.button)
                        .stroke(palette.border.color, lineWidth: 1)
                }
                .tint(palette.accentText.color)
                .accessibilityLabel(label)
        }
    }
}

extension View {
    /// 标签始终显示在框外，占位文字继续由原来的输入控件提供。
    func speakerInputStyle(label: String) -> some View {
        modifier(AppInputStyle(label: label))
    }
}

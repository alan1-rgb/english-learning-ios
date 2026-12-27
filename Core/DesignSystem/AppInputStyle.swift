import SwiftUI

/// Speaker Input（41:424）的“外部标签 + 圆角输入区域”。
/// 以已测 Email 样例作为应用内共用几何，不声称 Password 等未测变体也有同样的数值。
/// 修饰器不接管输入绑定、焦点或提交动作，因此 TextField 和 SecureField 均可复用。
private struct AppInputStyle: ViewModifier {
    // 从所在页面读取主题，切换外观时不用重建按钮、输入框或卡片。
    @Environment(\.appPalette) private var palette
    let label: String
    // 默认 nil 保持登录等非搜索输入框的实底；搜索页显式选择玻璃角色。
    let surfaceRole: GlassContentRole?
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
                .background {
                    if let surfaceRole {
                        AppGlassContentSurface(role: surfaceRole)
                    } else {
                        // 普通输入框保留原来的 1pt 居中边框；搜索输入由统一表面绘制。
                        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.button)
                        shape.fill(palette.inputSurface.color)
                            .overlay { shape.stroke(palette.border.color, lineWidth: 1) }
                    }
                }
                .tint(palette.accentText.color)
                .accessibilityLabel(label)
        }
    }
}

extension View {
    /// 标签始终显示在框外，占位文字继续由原来的输入控件提供。
    func speakerInputStyle(label: String, surfaceRole: GlassContentRole? = nil) -> some View {
        modifier(AppInputStyle(label: label, surfaceRole: surfaceRole))
    }
}

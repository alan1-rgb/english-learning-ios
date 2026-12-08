import SwiftUI

/// Speaker Button（41:13）的主按钮与 Outline 次按钮，共享尺寸和排版。
/// ButtonStyle 只包装 label：点击动作、加载状态和 disabled 条件仍由业务页面决定。
struct AppButtonStyle: ButtonStyle {
    enum Variant {
        case primary, secondary
    }

    let variant: Variant
    @Environment(\.isEnabled) private var isEnabled
    @ScaledMetric(relativeTo: .body) private var labelHeight = Tokens.Typography.labelLarge.lineHeight

    func makeBody(configuration: Configuration) -> some View {
        // 补读只给出静态状态名称，没有完整状态色表；这里用已有语义色提供原生操作反馈，
        // 不推测画布中央圆形覆盖层的触发方式，也不引入新的透明度、缩放或动画数值。
        let foreground = isEnabled
            ? (variant == .primary && !configuration.isPressed ? Tokens.Colors.onPrimary : Tokens.Colors.primary)
            : Tokens.Colors.textSecondary
        let background = !isEnabled ? Tokens.Colors.card
            : configuration.isPressed ? Tokens.Colors.surfaceBlue
            : variant == .primary ? Tokens.Colors.primary : Tokens.Colors.background
        let outline = isEnabled ? Tokens.Colors.primary : Tokens.Colors.border
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.button)

        configuration.label
            // Label Large 为 20/24、字距 -0.4；最小行高随 Dynamic Type 缩放，多行文字可继续增高。
            .designFont(Tokens.Typography.labelLarge.size, relativeTo: .body)
            .tracking(Tokens.Typography.labelLarge.letterSpacing)
            .multilineTextAlignment(.center)
            .frame(minHeight: labelHeight)
            .padding(.horizontal, Tokens.Spacing.lg)
            .padding(.vertical, Tokens.Spacing.sm)
            // 48、左右 20、上下 12 均来自 Button 的已测样例；宽度由文字或调用方的 frame 决定。
            .frame(minHeight: 48)
            .foregroundStyle(foreground)
            .tint(foreground)
            .background(background, in: shape)
            .overlay {
                if variant == .secondary {
                    // strokeBorder 将整条 1pt 描边画在内部，区别于跨越轮廓中心的 stroke。
                    shape.strokeBorder(outline, lineWidth: 1)
                }
            }
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == AppButtonStyle {
    /// 页面只需声明主次层级，所有按钮外观由同一实现维护。
    static var appPrimary: AppButtonStyle { AppButtonStyle(variant: .primary) }
    static var appSecondary: AppButtonStyle { AppButtonStyle(variant: .secondary) }
}

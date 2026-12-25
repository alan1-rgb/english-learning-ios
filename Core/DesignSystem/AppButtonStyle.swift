import SwiftUI

/// Speaker Button（41:13）的主按钮与 Outline 次按钮，共享尺寸和排版。
/// ButtonStyle 只包装 label：点击动作、加载状态和 disabled 条件仍由业务页面决定。
struct AppButtonStyle: ButtonStyle {
    // 从所在页面读取主题，切换外观时不用重建按钮、输入框或卡片。
    @Environment(\.appPalette) private var palette
    enum Variant {
        case primary, secondary
    }

    let variant: Variant
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var labelHeight = Tokens.Typography.labelLarge.lineHeight

    func makeBody(configuration: Configuration) -> some View {
        // 语义色保持与 Speaker 实测一致；按压微缩放（0.97）配合方案 B snappy 弹簧提供轻盈物理反馈，
        // 开启系统「减弱动态效果」时自动关闭缩放与弹簧动画，仅保留颜色态切换。
        let foreground = isEnabled
            ? (variant == .primary && !configuration.isPressed ? palette.onPrimary.color : palette.accentText.color)
            : palette.textDisabled.color
        let background = !isEnabled ? palette.card.color
            : configuration.isPressed ? palette.surfaceBlue.color
            : variant == .primary ? palette.primaryFill.color : palette.background.color
        let outline = isEnabled ? palette.primaryFill.color : palette.border.color
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.button, style: Tokens.Radius.cornerStyle)
        let pressScale = AppMotionPolicy.pressScale(
            isPressed: isEnabled && configuration.isPressed,
            reduceMotion: reduceMotion
        )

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
            .scaleEffect(pressScale)
            .appAnimation(Tokens.Motion.snappy, value: configuration.isPressed, reduceMotion: reduceMotion)
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == AppButtonStyle {
    /// 页面只需声明主次层级，所有按钮外观由同一实现维护。
    static var appPrimary: AppButtonStyle { AppButtonStyle(variant: .primary) }
    static var appSecondary: AppButtonStyle { AppButtonStyle(variant: .secondary) }
}

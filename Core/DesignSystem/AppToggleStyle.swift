import SwiftUI

/// 借用 English Tree 的胶囊轨道、圆形滑块及焦点描边，颜色统一取 Speaker。
/// 图稿没有可确认的控件尺寸，使用现有 32/24/4 间距阶梯及 44pt 触摸令牌进行 iOS 适配。
struct AppToggleStyle: ToggleStyle {
    /// 关闭态轨道填充色：直接基于 Speaker 的 textPrimary 派生 22% 不透明度中性灰。
    /// 浅色模式下 #131313@22% 叠加在 #F8F8F8 卡片上约为 #C6C6C6，深色模式下 #FFFFFF@22% 叠加在 #262626 卡片上约为 #565656，
    /// 相比旧版 border（浅色 #F2F2F2，对比度仅 1.05:1）在明暗双模下均清晰可辨，且不改动 Tokens.swift 实测色对。
    static let offTrackFill = Tokens.Colors.textPrimary.opacity(0.22)

    /// 禁用态关闭轨道填充色：适度降低不透明度，向用户表达当前不可操作。
    static let disabledOffTrackFill = Tokens.Colors.textPrimary.opacity(0.12)

    /// 非焦点关闭态轨道描边色：勾勒轻薄外轮廓，强化浅色卡片上的开关边界。
    static let offTrackStroke = Tokens.Colors.textPrimary.opacity(0.14)

    /// 圆形滑块轻投影色：在浅色关闭态轨道上为纯白圆球增加细微立体边界，防止白球与灰底发糊。
    static let thumbShadowColor = Tokens.Colors.textPrimary.opacity(0.14)

    /// 统一计算轨道填充色，同时供其他同类开关控件（如闪卡页「沉浸」开关）及单测复用。
    static func trackFill(isOn: Bool, isEnabled: Bool) -> Color {
        if isEnabled && isOn {
            return Tokens.Colors.primary
        }
        return isEnabled ? offTrackFill : disabledOffTrackFill
    }

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
            // 开关状态切换伴随轻选触觉确认；ToggleStyle.makeBody 非 @MainActor，显式派发主线程保证严格并发安全。
            Task { @MainActor in AppHaptics.tap() }
        } label: {
            HStack(spacing: Tokens.Spacing.md) {
                configuration.label
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Spacing.xs)
                Capsule()
                    .fill(Self.trackFill(isOn: configuration.isOn, isEnabled: isEnabled))
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(isEnabled ? Tokens.Colors.onPrimary : Tokens.Colors.textSecondary)
                            .shadow(color: Self.thumbShadowColor, radius: 1.5, y: 1)
                            .frame(width: Tokens.Spacing.xl, height: Tokens.Spacing.xl)
                            .padding(Tokens.Spacing.xxs)
                    }
                    .overlay {
                        // 焦点态高亮主蓝描边；非焦点开启态不需要灰边，关闭态使用轻描边勾勒轮廓。
                        let strokeColor: Color = isFocused
                            ? Tokens.Colors.primary
                            : (isEnabled && configuration.isOn ? .clear : Self.offTrackStroke)
                        Capsule().strokeBorder(strokeColor, lineWidth: 1)
                    }
                    .frame(width: Tokens.Spacing.xxl + Tokens.Spacing.xl, height: Tokens.Spacing.xxl)
                    .appAnimation(Tokens.Motion.standard, value: configuration.isOn, reduceMotion: reduceMotion)
            }
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        // 外观用自绘按钮，辅助技术仍读取原生 Toggle 的名称、开关值和操作，避免退化为普通按钮。
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.switch)
                .disabled(!isEnabled)
        }
    }
}

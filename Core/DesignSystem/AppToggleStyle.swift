import SwiftUI

/// 借用 English Tree 的胶囊轨道、圆形滑块及焦点描边，颜色统一取 Speaker。
/// 图稿没有可确认的控件尺寸，使用现有 32/24/4 间距阶梯及 44pt 触摸令牌进行 iOS 适配。
struct AppToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: Tokens.Spacing.md) {
                configuration.label
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Spacing.xs)
                Capsule()
                    .fill(isEnabled && configuration.isOn ? Tokens.Colors.primary : Tokens.Colors.border)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(isEnabled ? Tokens.Colors.onPrimary : Tokens.Colors.textSecondary)
                            .frame(width: Tokens.Spacing.xl, height: Tokens.Spacing.xl)
                            .padding(Tokens.Spacing.xxs)
                    }
                    .overlay {
                        Capsule().strokeBorder(isFocused ? Tokens.Colors.primary : Tokens.Colors.border,
                                               lineWidth: 1)
                    }
                    .frame(width: Tokens.Spacing.xxl + Tokens.Spacing.xl, height: Tokens.Spacing.xxl)
                    .animation(reduceMotion ? nil : Tokens.Motion.standard, value: configuration.isOn)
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

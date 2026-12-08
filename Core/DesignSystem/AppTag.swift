import SwiftUI

/// English Tree Badge & Chip 的“前置图标 + 文字 + 可选关闭按钮”结构。
/// 精确尺寸未读到，沿用现有排版、间距和圆角令牌；配色只取 Speaker。
struct AppTag: View {
    // 对应原稿 Filled / Outline 两种外观，业务页面只选择语义，不自行拼接背景和边框。
    enum Appearance { case filled, outline }

    let title: String
    var systemImage: String = "tag"
    var appearance: Appearance = .outline
    var remove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Image(systemName: systemImage).accessibilityHidden(true)
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            if let remove = remove {
                // 关闭按钮独立保留可访问名称和 44pt 点击区域；长标签换行，不挤掉关闭入口。
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .frame(minWidth: Tokens.TabBar.minimumTouchSize,
                               minHeight: Tokens.TabBar.minimumTouchSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除标签筛选：\(title)")
            }
        }
        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline)
        .foregroundStyle(appearance == .filled ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
        .padding(.horizontal, Tokens.Spacing.sm)
        .padding(.vertical, remove == nil ? Tokens.Spacing.xs : Tokens.Spacing.xxs)
        .background(appearance == .filled ? Tokens.Colors.primary : Tokens.Colors.surfaceBlue,
                    in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.button)
                .strokeBorder(Tokens.Colors.primary, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }
}

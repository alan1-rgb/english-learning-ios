import SwiftUI

/// 页面区分正文画布和分组画布；背景可伸入系统安全区，但滚动内容和按钮仍使用原来的安全区。
struct AppPageCanvas: ViewModifier {
    @Environment(\.appPalette) private var palette
    let grouped: Bool

    func body(content: Content) -> some View {
        let canvas = (grouped ? palette.groupedBackground : palette.background).color
        content
            .background { canvas.ignoresSafeArea(.container) }
            .toolbarBackground(canvas, for: .navigationBar)
            .tint(palette.accentText.color)
    }
}

extension View {
    /// 分组页使用较深的画布衬托独立卡片；连续正文页保留无分组画布。
    func appPageCanvas(grouped: Bool = false) -> some View {
        modifier(AppPageCanvas(grouped: grouped))
    }
}

/// 用显示比例换算物理像素，避免 2× 与 3× 屏幕使用同一条过粗的 1pt 分隔线。
struct AppHairline: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(palette.separator.color)
            .frame(height: Tokens.Separator.hairlineWidth(displayScale: displayScale))
            .accessibilityHidden(true)
    }
}

import SwiftUI

/// 只在玻璃内部柔化滚过的文字。玻璃本身已经提供磨砂，不能在全宽 Dock 背后
/// 再铺一层材质，也不向上羽化或向下覆盖 Home 指示条，否则会出现第二层灰色托盘。
struct BottomEdgeEffectBackdrop: View {
    let enableBlur: Bool
    @Environment(\.appPalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        // 降低透明度时，AppGlassCapsuleModifier 已经绘制实色胶囊和边框，无须另加底板。
        if enableBlur && !reduceTransparency {
            Capsule()
                .fill(LinearGradient(
                    colors: [palette.background.color.opacity(0), palette.background.color.opacity(0.35)],
                    startPoint: .top, endPoint: .bottom
                ))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// 在 iOS 26+ 上为滚动容器挂载系统公开 `.scrollEdgeEffectStyle(.soft, for: .bottom)` 的双守卫修饰器。
///
/// - 低版本 SDK（Xcode 16 / Swift < 6.2）或低版本系统（iOS 16–25）安全退化为无操作（由 `BottomEdgeEffectBackdrop` 接管）；
/// - 开启系统“降低透明度”时主动停用 `.soft` 边缘模糊，保持与纯色降级规范一致。
struct AppBottomScrollEdgeEffectModifier: ViewModifier {
    let edges: Edge.Set

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            content
                .scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// 为根容器或滚动页启用 iOS 26+ 原生滚动边缘柔化效果（含编译期/运行期双守卫与降低透明度降级）。
    func appBottomScrollEdgeEffect(for edges: Edge.Set = .bottom) -> some View {
        modifier(AppBottomScrollEdgeEffectModifier(edges: edges))
    }
}

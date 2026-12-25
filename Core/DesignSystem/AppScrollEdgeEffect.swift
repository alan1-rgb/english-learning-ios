import SwiftUI

/// 滚动边缘渐进隐没（`EdgeEffect`）几何与停点常量。
///
/// 用于消除悬浮胶囊底栏上方滚动内容的硬裁切边界，同时确保不占用额外布局高度。
enum AppScrollEdgeEffectMetrics {
    /// 底部渐隐羽化层向底栏上方额外延伸的绘制高度（单位：pt）。
    /// 注意：该高度只用于 `.background` 绘制层的负顶部外边距，绝不增加底栏自身的布局占高（维持 `65pt`）。
    static let topFeatherHeight: CGFloat = 20

    /// 渐进磨砂蒙版（`.ultraThinMaterial`）的竖向停点位置：
    /// 顶部完全透明（`0.0`），中段（`0.55`）起完全显现，形成自然的由清到柔过渡。
    static let blurMaskStops: [(location: CGFloat, opacity: Double)] = [
        (0.00, 0.00),
        (0.55, 1.00),
        (1.00, 1.00),
    ]

    /// 背景色多停点柔渐隐停点：
    /// 在胶囊背后逐步吸收穿透文字的视觉噪音，让底栏标签在任意滚动内容之上都清晰易读。
    static let scrimGradientStops: [(location: CGFloat, opacity: Double)] = [
        (0.00, 0.00),
        (0.30, 0.35),
        (0.65, 0.72),
        (1.00, 0.90),
    ]
}

/// 悬浮底栏底层渐进隐没背景（纯公开 SwiftUI API，零私有滤镜）。
///
/// 挂载在 `RootTabBarDock` 的 `.background` 槽位中，具有以下特性：
/// 1. **零布局占高侵占**：通过 `.background` 承载，不改变 `RootTabBarDock` 本身的 `65pt` 布局高度；
/// 2. **零触摸拦截**：全程标注 `.allowsHitTesting(false)`，滚动与点击事件完全穿透到下方列表；
/// 3. **三档无障碍协同**：
///    - 正常态：iOS 16–25 铺设「`.ultraThinMaterial` 竖向渐变蒙版 + 背景色四停点柔渐隐」，向上羽化 `20pt`、向下延伸覆盖 Home Indicator；
///      iOS 26+ 在系统原生 `.scrollEdgeEffectStyle(.soft, for: .bottom)` 之上保留柔和护边，避免文字直穿液态玻璃；
///    - `reduceTransparency == true`：彻底关闭所有半透明与渐进磨砂，退回不透明 `palette.background.color` + 顶部物理 1px `palette.separator.color` 分界线，杜绝文字重影。
struct BottomEdgeEffectBackdrop: View {
    /// 业务层是否允许启用模糊/渐进隐没效果，默认 `true`。
    let enableBlur: Bool

    // 护边与根画布共用同一主题：OLED 的黑位是 #000000，不能再使用旧令牌的 #131313。
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// 复用与胶囊一致的三条件无障碍门控，确保底栏主体与底部边缘护边同步降级。
    private var renderMode: GlassRenderMode {
        GlassSurfacePolicy.resolve(
            enableBlur: enableBlur,
            reduceTransparency: reduceTransparency,
            tintAlpha: GlassSurfacePolicy.defaultTintAlpha(for: colorScheme)
        )
    }

    var body: some View {
        switch renderMode {
        case .opaqueFallback:
            // 降低透明度开启时：改用 100% 不透明背景铺满至 Home Indicator，并在底栏上沿画一条物理 1px 分界线。
            ZStack(alignment: .top) {
                palette.background.color
                    .ignoresSafeArea(.container, edges: .bottom)
                Rectangle()
                    .fill(palette.separator.color)
                    .frame(height: Tokens.Separator.hairlineWidth(displayScale: displayScale))
            }
            .allowsHitTesting(false)

        case .nativeLiquidGlass:
            // iOS 26+ 已由系统 `.scrollEdgeEffectStyle(.soft, for: .bottom)` 驱动主滚动柔化，
            // 这里仅在底栏及 Home Indicator 背后叠加极轻的背景柔渐隐护边，增强胶囊文字可读性。
            LinearGradient(
                stops: [
                    .init(color: palette.background.color.opacity(0.0), location: 0.00),
                    .init(color: palette.background.color.opacity(0.18), location: 0.45),
                    .init(color: palette.background.color.opacity(0.55), location: 1.00),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .padding(.top, -AppScrollEdgeEffectMetrics.topFeatherHeight)
            .ignoresSafeArea(.container, edges: .bottom)
            .allowsHitTesting(false)

        case .regularMaterial:
            // iOS 16–25：使用两层纯公开 API 组合模拟渐进隐没——
            // 第一层：`.ultraThinMaterial` 配竖向渐变遮罩，实现由清到柔的边缘过渡；
            // 第二层：主题背景色四停点渐隐，柔和吸收滚入底栏背后的深色文字。
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .mask {
                        LinearGradient(
                            stops: AppScrollEdgeEffectMetrics.blurMaskStops.map {
                                Gradient.Stop(color: Color.black.opacity($0.opacity), location: $0.location)
                            },
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                LinearGradient(
                    stops: AppScrollEdgeEffectMetrics.scrimGradientStops.map {
                        Gradient.Stop(color: palette.background.color.opacity($0.opacity), location: $0.location)
                    },
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .padding(.top, -AppScrollEdgeEffectMetrics.topFeatherHeight)
            .ignoresSafeArea(.container, edges: .bottom)
            .allowsHitTesting(false)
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

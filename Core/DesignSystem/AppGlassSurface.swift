import SwiftUI

/// 悬浮胶囊与导航栏材质的三档渲染模式。
///
/// 按系统版本与无障碍开关自动路由：
/// 1. `nativeLiquidGlass`：iOS 26+ 且未开启“降低透明度”时，调用系统原生 `.glassEffect` 液态玻璃；
/// 2. `regularMaterial`：iOS 16–25（或低版本 SDK 编译环境）且未开启“降低透明度”时，使用系统材质、独立边光与有条件的局部折射；
/// 3. `opaqueFallback`：开启“降低透明度”、显式关闭模糊，或表面本身几乎不透明（`alpha >= 0.95`）时，强制退回不透明纯色表面与清晰边框。
enum GlassRenderMode: Equatable, Hashable, Sendable {
    /// Tier 1：iOS 26+ 原生液态玻璃（`.glassEffect`）。
    case nativeLiquidGlass
    /// Tier 2：iOS 16–25 标准系统毛玻璃材质（`.regularMaterial`）。
    case regularMaterial
    /// Tier 3：无障碍降级或非透明场景下的纯色不透明表面。
    case opaqueFallback
}

/// 材质渲染三条件无障碍门控纯函数模型。
///
/// 设计依据：合并版设计规范第 2.3 节三条件模糊门控规则，
/// 必须同时满足以下三个条件才允许启用毛玻璃/液态玻璃：
/// 1. 业务允许模糊（`enableBlur == true`）；
/// 2. 用户未在系统「辅助功能 → 显示与文字大小」中开启“降低透明度”（`reduceTransparency == false`）；
/// 3. 表面着墨透明度未达到几乎不透明的阈值（`tintAlpha < 0.95`）。
///
/// 将判定逻辑抽成不依赖视图环境的纯函数，既让运行时视图树保持单一真值，
/// 也能让单元测试在不依赖真机系统开关的情况下 100% 确定性覆盖全部分支。
enum GlassSurfacePolicy {
    /// 透明度阈值：当着墨不透明度达到或超过 95% 时，视觉上已接近纯色，不再叠加耗性能的实时模糊。
    static let opaqueAlphaThreshold: Double = 0.95

    /// 浅色外观下的标准玻璃着墨不透明度（白底叠白 `@10%`，对齐规范 2.3 节 `.regular` 比例）。
    static let lightGlassTintAlpha: Double = 0.10

    /// 深色外观下的标准玻璃着墨不透明度（暗底叠极轻白 `@2.5%`，防止深色底栏泛灰发白）。
    static let darkGlassTintAlpha: Double = 0.025

    /// 胶囊外框轻悬浮投影参数（仅用于 Tier 2 `.regularMaterial` 档位；
    /// Tier 1 由系统原生液态玻璃托管投影，Tier 3 不透明降级关闭投影避免残影）。
    // 下列参数只供新兼容底栏使用；旧 A/B 分支在原位置保留历史值，原生投影交给系统。
    static let lightShadowOpacity: Double = 0.16
    static let darkShadowOpacity: Double = 0.36
    static let shadowRadius: CGFloat = 12
    static let shadowYOffset: CGFloat = 4

    /// 判断当前编译 SDK 与运行系统是否同时具备 iOS 26 原生液态玻璃能力。
    ///
    /// 为什么要写“编译期 + 运行期”双重守卫？
    /// - `#if compiler(>=6.2)`（编译期守卫）：在 Xcode 16（Swift 6.0/6.1 + iOS 18 SDK）上编译时，
    ///   直接跳过 iOS 26 新 API 符号，避免低版本 Xcode 报错找不到 `.glassEffect`；
    /// - `if #available(iOS 26.0, *)`（运行期守卫）：即使使用 Xcode 26（iOS 26 SDK）构建，
    ///   安装包运行在 iOS 16–25 设备上时也会在运行期安全回退，绝不发生符号缺失闪退。
    static var runtimeSupportsLiquidGlass: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    /// 按当前外观返回默认玻璃着墨透明度。
    static func defaultTintAlpha(for colorScheme: ColorScheme) -> Double {
        colorScheme == .dark ? darkGlassTintAlpha : lightGlassTintAlpha
    }

    /// 决策当前应采用的材质渲染档位（纯函数，无任何全局副作用）。
    ///
    /// - Parameters:
    ///   - enableBlur: 业务层是否允许启用模糊/玻璃材质，默认 `true`。
    ///   - reduceTransparency: 系统无障碍「降低透明度」开关状态（来自 `@Environment(\.accessibilityReduceTransparency)`）。
    ///   - tintAlpha: 叠加在玻璃上的着墨透明度（0.0 ~ 1.0）。
    ///   - supportsLiquidGlass: 当前环境是否支持 iOS 26 原生液态玻璃，默认读取 `runtimeSupportsLiquidGlass`。
    /// - Returns: 最终生效的 `GlassRenderMode`。
    static func resolve(
        enableBlur: Bool = true,
        reduceTransparency: Bool,
        tintAlpha: Double,
        supportsLiquidGlass: Bool = runtimeSupportsLiquidGlass
    ) -> GlassRenderMode {
        // 最高优先级：只要禁用模糊、开启系统“降低透明度”或透明度已接近纯色，一律强制降级为不透明纯色底。
        if !enableBlur || reduceTransparency || tintAlpha >= opaqueAlphaThreshold {
            return .opaqueFallback
        }
        // 在满足无障碍与透明度前提下，优先使用 iOS 26+ 原生液态玻璃，低版本优雅回退到 `.regularMaterial`。
        return supportsLiquidGlass ? .nativeLiquidGlass : .regularMaterial
    }

    /// 按渲染档位决定选中态胶囊的不透明度：
    /// - 原生液态玻璃下采用 85% 不透明度，让底层玻璃折射质感隐约透出，同时保持清晰的选中蓝底识别；
    /// - `.regularMaterial` 与 `.opaqueFallback` 下保持 100% 实色蓝底，确保对比度稳定。
    static func selectedCapsuleOpacity(for mode: GlassRenderMode) -> Double {
        mode == .nativeLiquidGlass ? 0.85 : 1.0
    }

    /// 色板里的强调蓝原本面向页面底色，在蓝色选中底上只有约 3.54～4.45:1。
    /// 仅调整底栏前景；原生底为 85% 时还要为最亮或最暗的透底留余量，不能修改全站品牌色。
    static func selectedForeground(palette: ThemePalette, mode: GlassRenderMode) -> ThemeColorSpec {
        let translucent = mode == .nativeLiquidGlass
        if palette == .light { return ThemeColorSpec(hex: translucent ? 0x004FB8 : 0x0059C8) }
        if palette == .darkTinted { return ThemeColorSpec(hex: translucent ? 0x96D6FF : 0x57B6FF) }
        return ThemeColorSpec(hex: translucent ? 0x79BBFF : 0x61A6FF)
    }

    /// 按无障碍状态决定底栏非选中态图标与标签的前景不透明度：
    /// - 常态保持 0.65，与选中态主蓝形成清晰主次层次；
    /// - 开启“降低透明度”或系统“增强对比度”时自动抬高至 0.85，保证文字与图标在不透明卡片底上更易读。
    static func inactiveItemOpacity(
        reduceTransparency: Bool,
        increasedContrast: Bool
    ) -> Double {
        (reduceTransparency || increasedContrast) ? 0.85 : 0.65
    }
}

/// 为悬浮胶囊容器施加三档自适应材质背景、高光内描边与悬浮投影的视图修饰器。
///
/// 全部基于 SwiftUI、UIKit 与 Core Image 公开 API 实现，严禁操作任何底层私有滤镜或图层。
struct AppGlassCapsuleModifier: ViewModifier {
    let enableBlur: Bool
    let tintAlphaOverride: Double?
    let interactive: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Environment(\.appPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 当前外观与覆盖配置计算后的着墨透明度。
    private var effectiveTintAlpha: Double {
        tintAlphaOverride ?? GlassSurfacePolicy.defaultTintAlpha(for: colorScheme)
    }

    /// 根据三条件无障碍门控计算当前档位。
    private var renderMode: GlassRenderMode {
        GlassSurfacePolicy.resolve(
            enableBlur: enableBlur,
            reduceTransparency: reduceTransparency,
            tintAlpha: effectiveTintAlpha
        )
    }

    /// 玻璃着墨层颜色：浅/深均叠加柔和白光（深色仅 2.5% 避免灰蒙感）。
    private var glassTintColor: Color {
        Color.white.opacity(effectiveTintAlpha)
    }

    /// Tier 2（`.regularMaterial`）专用的顶亮底柔微高光内描边渐变，
    /// 用来模拟真实玻璃顶部受光、底部柔和收敛的边缘折射感。
    private var rimHighlightGradient: LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.24),
                    Color.white.opacity(0.08),
                    Color.white.opacity(0.14),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.75),
                    Color.black.opacity(0.06),
                    Color.black.opacity(0.10),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    /// Tier 3 不透明降级态的边框颜色：常规使用当前色板的 `border`，
    /// 当用户同时开启系统“增强对比度”时改用更清晰的 `separator` 强化轮廓。
    private var fallbackBorderColor: Color {
        colorSchemeContrast == .increased ? palette.separator.color : palette.border.color
    }

    func body(content: Content) -> some View {
        switch renderMode {
        case .nativeLiquidGlass:
            // Tier 1：iOS 26+ 原生液态玻璃；需用双守卫包裹以确保 Xcode 16 同样可顺利编译。
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                let glassStyle: SwiftUI.Glass = interactive && !reduceMotion
                    ? .regular.tint(glassTintColor).interactive()
                    : .regular.tint(glassTintColor)
                content
                    .glassEffect(glassStyle, in: Capsule())
                    .overlay {
                        // 原生只复用透明轮廓。不包第二个材质、不采样、不裁切系统阴影与按钮。
                        if GlassExperiment.highlights && !GlassExperiment.legacy && GlassExperiment.nativeRim {
                            GlassRimRepresentable(dark: colorScheme == .dark, scale: displayScale,
                                                  increased: colorSchemeContrast == .increased)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                regularMaterialSurface(for: content)
            }
            #else
            regularMaterialSurface(for: content)
            #endif

        case .regularMaterial:
            regularMaterialSurface(for: content)

        case .opaqueFallback:
            // Tier 3：严格移除所有模糊材质与阴影，退回不透明纯色胶囊 + 1pt 清晰实线边框。
            content
                .background(palette.card.color, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(fallbackBorderColor, lineWidth: 1)
                }
        }
    }

    /// 仅兼容档经过此分支。新背景在按钮下方独立裁剪，不能对整栏使用 clipShape 或变形滤镜。
    @ViewBuilder
    private func regularMaterialSurface(for content: Content) -> some View {
        if GlassExperiment.legacy {
            legacyMaterialSurface(for: content)
        } else {
            content.background {
                GlassSurfaceRepresentable(tintAlpha: effectiveTintAlpha)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// B2 旧实现仅供对照和紧急回滚。必须与 UIKit 互斥，避免两次模糊和两道投影。
    @ViewBuilder
    private func legacyMaterialSurface(for content: Content) -> some View {
        let hairline = Tokens.Separator.hairlineWidth(displayScale: displayScale)
        let shadowOpacity = colorScheme == .dark ? 0.36 : 0.10

        content
            .background {
                ZStack {
                    Capsule()
                        .fill(.regularMaterial)
                    Capsule()
                        .fill(glassTintColor)
                }
            }
            .overlay {
                // strokeBorder 绘制在胶囊内侧，不会撑大尺寸，也不会在父容器裁剪时被吃掉半像素。
                Capsule()
                    .strokeBorder(rimHighlightGradient, lineWidth: hairline)
            }
            .shadow(
                color: Color.black.opacity(shadowOpacity),
                radius: 14,
                x: 0,
                y: 6
            )
    }
}

/// 通用自绘顶栏/导航栏条件材质底座修饰器（B2 沉淀底座，供后续页面视觉批次按需接入）。
///
/// 说明：
/// - 系统原生大标题导航栏（如「我的课程」「我的」及二级页）应保持系统默认材质，不主动覆写 `.toolbarBackground`；
/// - 自绘顶栏（如首页、学习、聊天页）本批不改变其占高与布局结构以守住首屏回归基线，
///   未来视觉翻新时可直接复用本修饰器，一键获得三条件无障碍门控与物理 1px 底分界线。
struct AppChromeBarSurfaceModifier: ViewModifier {
    let enableBlur: Bool
    let showsBottomSeparator: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var renderMode: GlassRenderMode {
        GlassSurfacePolicy.resolve(
            enableBlur: enableBlur,
            reduceTransparency: reduceTransparency,
            tintAlpha: GlassSurfacePolicy.defaultTintAlpha(for: colorScheme)
        )
    }

    func body(content: Content) -> some View {
        let hairline = Tokens.Separator.hairlineWidth(displayScale: displayScale)
        content
            .background {
                switch renderMode {
                case .nativeLiquidGlass, .regularMaterial:
                    ZStack {
                        Rectangle().fill(.regularMaterial)
                        Rectangle().fill(
                            Color.white.opacity(GlassSurfacePolicy.defaultTintAlpha(for: colorScheme))
                        )
                    }
                    .ignoresSafeArea(.container, edges: .top)
                case .opaqueFallback:
                    Tokens.Colors.background
                        .ignoresSafeArea(.container, edges: .top)
                }
            }
            .overlay(alignment: .bottom) {
                if showsBottomSeparator {
                    Rectangle()
                        .fill(Tokens.Colors.separator)
                        .frame(height: hairline)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    /// 为悬浮胶囊组件（如底部 `CapsuleTabBar`）施加自适应液态玻璃 / `.regularMaterial` / 纯色降级表面。
    ///
    /// - Parameters:
    ///   - enableBlur: 是否启用模糊/液态玻璃材质，默认 `true`。
    ///   - tintAlpha: 可选覆盖默认玻璃着墨不透明度；为 `nil` 时按浅色 10% / 深色 2.5% 自动选择。
    ///   - interactive: 在 iOS 26+ 原生液态玻璃上是否开启交互折射反馈，默认 `true`。
    func appGlassCapsule(
        enableBlur: Bool = true,
        tintAlpha: Double? = nil,
        interactive: Bool = true
    ) -> some View {
        modifier(
            AppGlassCapsuleModifier(
                enableBlur: enableBlur,
                tintAlphaOverride: tintAlpha,
                interactive: interactive
            )
        )
    }

    /// 为自绘顶部导航栏提供统一的条件材质与物理 1px 底分界线底座（预留给后续页面视觉批次复用）。
    func appChromeBarSurface(
        enableBlur: Bool = true,
        showsBottomSeparator: Bool = true
    ) -> some View {
        modifier(
            AppChromeBarSurfaceModifier(
                enableBlur: enableBlur,
                showsBottomSeparator: showsBottomSeparator
            )
        )
    }
}

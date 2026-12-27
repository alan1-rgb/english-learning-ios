import Combine
import SwiftUI

/// 页面只指定用途，圆角、底色和能否使用实时材质在这里统一决定。
/// 例如设置组和课程组的圆角相同，但设置组需要更明显的迎光面。
enum GlassContentRole: CaseIterable, Equatable {
    case card, compactGroup, settingsGroup, overview, study, login
    case searchEntry, fixedSearch, embeddedSearch

    var radius: CGFloat {
        switch self {
        case .compactGroup, .settingsGroup, .searchEntry: return Tokens.CompactList.cardRadius
        case .fixedSearch, .embeddedSearch: return Tokens.Radius.button
        case .study, .overview: return Tokens.Radius.floating
        case .card, .login: return Tokens.Radius.card
        }
    }

    func radius(in size: CGSize) -> CGFloat {
        min(radius, max(0, min(size.width, size.height) / 2))
    }

    func base(in palette: ThemePalette) -> ThemeColorSpec {
        switch self {
        case .searchEntry, .fixedSearch, .embeddedSearch: return palette.inputSurface
        default: return palette.card
        }
    }

    /// 无障碍设置先于设备能力生效。登录卡即使在新系统上也保持实底。
    func mode(reduceTransparency: Bool, tintAlpha: Double,
              supportsLiquidGlass: Bool = GlassSurfacePolicy.runtimeSupportsLiquidGlass) -> GlassRenderMode {
        GlassSurfacePolicy.resolve(enableBlur: self != .login, reduceTransparency: reduceTransparency,
                                   tintAlpha: tintAlpha, supportsLiquidGlass: supportsLiquidGlass)
    }

    /// 只有固定的输入槽和个人概览可以申请系统材质。大字号把卡片撑高时，
    /// 只降低背景的绘制成本，不限制正文尺寸，也不截掉超出预算的文字。
    func allowsMaterial(in size: CGSize) -> Bool {
        (self == .fixedSearch || self == .overview) && size.width > 0 && size.height > 0
            && size.width <= 768 && size.height <= 360 && size.width * size.height <= 160_000
    }

    /// 白色着墨先合成在主题底上，不让下一行文字透到当前卡片。
    func fill(in palette: ThemePalette, tintAlpha: Double) -> ThemeColorSpec {
        ThemeColorSpec(hex: 0xFFFFFF, alpha: tintAlpha).composited(over: base(in: palette))
    }

    /// 浅色卡上白叠白没有明暗变化，因此背光端用稍暗的卡色；深色卡则从高一层的
    /// 表面色过渡到普通卡色。中间仍取全站统一的着墨色，不给每个设置项单独调透明度。
    func gradientStops(in palette: ThemePalette, tintAlpha: Double) -> [ThemeColorSpec] {
        let tint = fill(in: palette, tintAlpha: tintAlpha)
        guard self == .settingsGroup else { return [tint] }
        return palette == .light ? [tint, palette.cardSubtle] : [palette.elevatedSurface, tint, palette.card]
    }
}

/// 沿连续圆角向内画光带。矩形长边不适用胶囊的法线算法，因此只取 G1 的迎光、侧光、
/// 背光三个方向的颜色，用矢量渐变连接，不为整张长卡生成位图。
private struct GlassContentRim: View {
    let shape: RoundedRectangle
    let dark: Bool
    let increased: Bool
    let scale: CGFloat

    private func gradient(at distance: CGFloat) -> LinearGradient {
        let pixel = Tokens.Separator.hairlineWidth(displayScale: scale)
        func color(_ normal: CGVector) -> Color {
            let sample = GlassOptics.Sample(normal: normal, distance: distance)
            let light = sample.rimColor(pixel: pixel, dark: dark, increased: increased)
            return (light.white ? Color.white : Color.black).opacity(Double(light.alpha))
        }
        return LinearGradient(colors: [color(CGVector(dx: -0.6, dy: -0.8)),
                                       color(CGVector(dx: 0.8, dy: -0.6)),
                                       color(CGVector(dx: 0.6, dy: 0.8))],
                              startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        let core = GlassOptics.rimCore
        let depth = GlassOptics.rimDepth - core
        // 将柔光分成接近一个物理像素宽的窄带。stroke 沿路径两侧各画一半，
        // 所以要把路径移到每带中心，这样柔光才不会盖住外侧的核心轮廓。
        let count = max(1, Int((depth * scale).rounded()))
        let width = depth / CGFloat(count)
        ZStack {
            shape.strokeBorder(gradient(at: core / 2), lineWidth: core)
            ForEach(0..<count, id: \.self) { index in
                let center = core + (CGFloat(index) + 0.5) * width
                shape.inset(by: center).stroke(gradient(at: center), lineWidth: width)
            }
        }
    }
}

/// 只在有资格使用完整材质的背景上监听电量和温度；列表中的普通卡没有观察者。
/// 直接使用 SwiftUI 材质，不创建 G1 的 GlassSurfaceView，也就不会抢占底栏的采样源。
private struct BoundedGlassMaterial<Lightweight: View>: View {
    let mode: GlassRenderMode
    let tintAlpha: Double
    let rim: GlassContentRim
    @ViewBuilder let lightweight: () -> Lightweight
    @State private var available = Self.hasBudget

    private static var hasBudget: Bool {
        let process = ProcessInfo.processInfo
        return GlassFrameBudget.canSample(lowPower: process.isLowPowerModeEnabled, thermal: process.thermalState)
    }

    var body: some View {
        Group {
            if !available {
                lightweight()
            } else {
                #if compiler(>=6.2)
                if #available(iOS 26.0, *), mode == .nativeLiquidGlass {
                    // 原生玻璃已经提供轮廓和折射，不再叠第二层模糊或自绘边光。
                    Color.clear.glassEffect(.regular.tint(Color.white.opacity(tintAlpha)), in: rim.shape)
                } else {
                    compatible
                }
                #else
                compatible
                #endif
            }
        }
        .onAppear { available = Self.hasBudget }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .merge(with: NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification))
            .receive(on: DispatchQueue.main)) { _ in available = Self.hasBudget }
    }

    private var compatible: some View {
        rim.shape.fill(.regularMaterial)
            .overlay { rim.shape.fill(Color.white.opacity(tintAlpha)) }
            .overlay { if GlassExperiment.highlights { rim } }
    }
}

struct AppGlassContentSurface: View {
    let role: GlassContentRole
    @Environment(\.appPalette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        // 放在 background 内的 GeometryReader 只读已排好的尺寸，不会反向撑开卡片。
        // appPalette 已优先处理手动主题，避免深蓝卡在浅色系统中误用白天的边光。
        GeometryReader { geometry in
            let dark = palette != .light
            let alpha = GlassSurfacePolicy.defaultTintAlpha(for: dark ? .dark : .light)
            let mode = role.mode(reduceTransparency: reduceTransparency, tintAlpha: alpha)
            let shape = RoundedRectangle(cornerRadius: role.radius(in: geometry.size), style: Tokens.Radius.cornerStyle)
            let rim = GlassContentRim(shape: shape, dark: dark, increased: contrast == .increased, scale: scale)
            if mode == .opaqueFallback {
                shape.fill(role.base(in: palette).color)
                    .overlay { shape.strokeBorder((contrast == .increased ? palette.separator : palette.border).color, lineWidth: 1) }
            } else if role.allowsMaterial(in: geometry.size) {
                BoundedGlassMaterial(mode: mode, tintAlpha: alpha, rim: rim) {
                    lightweight(rim, alpha: alpha)
                }
                .environment(\.colorScheme, dark ? .dark : .light)
            } else {
                lightweight(rim, alpha: alpha)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func lightweight(_ rim: GlassContentRim, alpha: Double) -> some View {
        let colors = role.gradientStops(in: palette, tintAlpha: alpha).map(\.color)
        return ZStack {
            if colors.count == 1 {
                rim.shape.fill(colors[0])
            } else {
                rim.shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            if GlassExperiment.highlights { rim }
        }
    }
}

extension View {
    /// 已有布局内距的分组和搜索框只换背景，不改变内容的身份、焦点或手势。
    func glassContentBackground(_ role: GlassContentRole) -> some View {
        background { AppGlassContentSurface(role: role) }
    }

    /// 只有替换 speakerCard 时才补一次原有内距。聊天和根容器继续使用旧入口。
    func glassCard(_ role: GlassContentRole = .card) -> some View {
        padding(Tokens.Spacing.md).glassContentBackground(role)
    }
}

extension AppStateView {
    /// 独立状态卡已自带内距和最小高度，先关掉旧底再换玻璃。kind 保存了重试动作及其
    /// 无障碍标识，原样传递即可；原生 List 行仍用 inCard: false，不调用这个方法。
    func glassStateCard() -> some View {
        AppStateView(kind: kind, inCard: false, compact: compact, usesPrimaryAction: usesPrimaryAction)
            .glassContentBackground(.card)
    }
}

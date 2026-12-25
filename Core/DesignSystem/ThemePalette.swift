import Foundation
import SwiftUI
import UIKit

/// 方案 B 视觉体系支持的三套核心主题：
/// - `light`：浅色模式（Day），适合白天高亮度环境；
/// - `darkOLED`：深色纯黑 OLED 模式（Night），画布底为 `#000000`，靠 6 级暗灰海拔区分层次；
/// - `darkTinted`：深蓝着墨深色模式（Night Tinted），以 `#2EA6FF` 为基准通过 HSB 乘数派生蓝灰阶梯，夜间柔和护眼。
///
/// 说明：批次 B1 先建立稳定的枚举与色板真值，不修改 `AppDisplayPreferences` 当前的持久化逻辑，
/// 后续在 B2 批次中再把此枚举接入设置页主题选择器与根视图环境注入。
enum AppTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case light
    case darkOLED
    case darkTinted

    /// 遵循 `Identifiable`，让 SwiftUI 的 `ForEach` 可以直接遍历三套主题。
    var id: String { rawValue }

    /// 判断当前主题是否属于深色外观（纯黑 OLED 与深蓝着墨都属于深色）。
    var isDark: Bool {
        self != .light
    }

    /// 映射到系统级 `ColorScheme`，供后续 B2 根容器驱动状态栏文字与系统弹窗外观。
    var preferredColorScheme: ColorScheme {
        isDark ? .dark : .light
    }

    /// 便捷获取当前主题对应的完整色板数据。
    var palette: ThemePalette {
        ThemePalette.palette(for: self)
    }
}

/// 不可变的颜色规格值类型，用来精确保存一个 24 位 RGB 十六进制色值（如 `0x007AFF`）与不透明度（`0.0...1.0`）。
///
/// 为什么不直接把 `SwiftUI.Color` 存在结构体里？
/// 因为 `SwiftUI.Color` 是不透明渲染句柄，在单元测试里很难直接读出精确的 RGB 数值，
/// 而用 `ThemeColorSpec` 先存纯数据，既能随时转成 `Color` / `UIColor` 给界面使用，
/// 也能在不启动渲染管线的情况下精确计算 WCAG 2.1 对比度与 HSB 派生色。
struct ThemeColorSpec: Equatable, Hashable, Sendable {
    /// 表示色相（Hue）、饱和度（Saturation）、明度（Brightness）的结构体，各通道均为 `0.0...1.0`。
    struct HSB: Equatable, Sendable {
        let hue: Double
        let saturation: Double
        let brightness: Double
    }

    /// 24 位 RGB 十六进制值（格式 `0xRRGGBB`，高 8 位固定清零）。
    let hex: UInt32
    /// 不透明度，范围固定钳制在 `0.0`（全透明）到 `1.0`（完全不透明）之间。
    let alpha: Double

    /// 使用 `0xRRGGBB` 十六进制数与可选不透明度初始化颜色规格。
    init(hex: UInt32, alpha: Double = 1.0) {
        self.hex = hex & 0xFFFFFF
        self.alpha = min(max(alpha, 0.0), 1.0)
    }

    /// 归一化红色通道（`0.0...1.0`）：右移 16 位取出最高字节后除以 255。
    var red: Double {
        Double((hex >> 16) & 0xFF) / 255.0
    }

    /// 归一化绿色通道（`0.0...1.0`）：右移 8 位取出中间字节后除以 255。
    var green: Double {
        Double((hex >> 8) & 0xFF) / 255.0
    }

    /// 归一化蓝色通道（`0.0...1.0`）：取最低字节后除以 255。
    var blue: Double {
        Double(hex & 0xFF) / 255.0
    }

    /// 转换为 UIKit 的 `UIColor`，便于在动态颜色闭包或 UIKit 桥接组件中使用。
    var uiColor: UIColor {
        UIColor(
            red: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(alpha)
        )
    }

    /// 转换为 SwiftUI 的 `Color`，供视图层直接渲染。
    var color: Color {
        Color(uiColor: uiColor)
    }

    /// 返回同 RGB 但替换为新不透明度的颜色规格（不会修改原值）。
    func withAlpha(_ newAlpha: Double) -> ThemeColorSpec {
        ThemeColorSpec(hex: hex, alpha: newAlpha)
    }

    /// 将当前颜色（作为前景）按标准 Source-Over 公式叠放到 `background` 上，得到合成后的不透明颜色规格。
    /// 公式：`out = fg * alpha + bg * (1 - alpha)`。
    func composited(over background: ThemeColorSpec) -> ThemeColorSpec {
        let blended = Self.blendChannels(foreground: self, over: background)
        return Self.fromRGB(red: blended.red, green: blended.green, blue: blended.blue, alpha: 1.0)
    }

    /// 计算当前颜色（忽略透明度，按实色 sRGB 计算）的 WCAG 2.1 相对亮度（范围 `0.0` 纯黑 ～ `1.0` 纯白）。
    ///
    /// 公式依据 W3C WCAG 2.1：
    /// 先对 sRGB 通道做伽马线性化（阈值 `0.04045`），再按人眼对绿/红/蓝的敏感权重
    /// `0.2126 * R + 0.7152 * G + 0.0722 * B` 加权求和。
    var relativeLuminance: Double {
        Self.relativeLuminance(red: red, green: green, blue: blue)
    }

    /// 计算当前颜色作为前景铺在 `background` 背景上时的 WCAG 2.1 对比度比值（范围 `1.0` ～ `21.0`）。
    ///
    /// 说明：如果前景带有透明度（`alpha < 1.0`），会先用未量化的浮点通道执行 Source-Over 合成，
    /// 避免 8 位整数四舍五入带来微小精度误差，再按 `(max(L1, L2) + 0.05) / (min(L1, L2) + 0.05)` 求比值。
    /// 常见门槛：普通正文 AA ≥ `4.5:1`、AAA ≥ `7.0:1`，大字/按钮底 ≥ `3.0:1`（本 App 按钮守卫 ≥ `4.02:1`）。
    func contrastRatio(over background: ThemeColorSpec) -> Double {
        let blended = Self.blendChannels(foreground: self, over: background)
        let fgLuminance = Self.relativeLuminance(red: blended.red, green: blended.green, blue: blended.blue)
        let bgLuminance = Self.relativeLuminance(red: background.red, green: background.green, blue: background.blue)
        let lighter = max(fgLuminance, bgLuminance)
        let darker = min(fgLuminance, bgLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// 计算人眼感知亮度（ITU-R BT.601 标准：`0.299 * R + 0.587 * G + 0.114 * B`，范围 `0.0...1.0`）。
    /// 用于方案 B 第 1.4 节的高亮强调色压暗判定与聊天气泡前景黑/白字自动反色。
    var perceivedLightness: Double {
        0.299 * red + 0.587 * green + 0.114 * blue
    }

    /// 纯数学 sRGB → HSB（HSV）转换，各分量范围为 `0.0...1.0`。
    /// 使用纯数学公式而非 UIKit `getHue`，可确保跨平台与不同显示色域下结果 100% 确定一致。
    var hsb: HSB {
        let maxChannel = max(red, green, blue)
        let minChannel = min(red, green, blue)
        let delta = maxChannel - minChannel

        let brightness = maxChannel
        let saturation = maxChannel == 0 ? 0.0 : delta / maxChannel

        let hue: Double
        if delta == 0 {
            hue = 0.0
        } else if maxChannel == red {
            let segment = (green - blue) / delta
            hue = (segment < 0 ? segment + 6.0 : segment) / 6.0
        } else if maxChannel == green {
            hue = (((blue - red) / delta) + 2.0) / 6.0
        } else {
            hue = (((red - green) / delta) + 4.0) / 6.0
        }

        return HSB(hue: hue, saturation: saturation, brightness: brightness)
    }

    /// 从归一化 HSB 分量（均钳制到 `0.0...1.0`）构造颜色规格。
    static func fromHSB(
        hue: Double,
        saturation: Double,
        brightness: Double,
        alpha: Double = 1.0
    ) -> ThemeColorSpec {
        let clampedH = min(max(hue, 0.0), 1.0)
        let clampedS = min(max(saturation, 0.0), 1.0)
        let clampedB = min(max(brightness, 0.0), 1.0)

        if clampedS == 0 {
            return fromRGB(red: clampedB, green: clampedB, blue: clampedB, alpha: alpha)
        }

        let sector = clampedH * 6.0
        let sectorIndex = Int(floor(sector)) % 6
        let fraction = sector - floor(sector)

        let p = clampedB * (1.0 - clampedS)
        let q = clampedB * (1.0 - clampedS * fraction)
        let t = clampedB * (1.0 - clampedS * (1.0 - fraction))

        let (r, g, b): (Double, Double, Double)
        switch sectorIndex {
        case 0: (r, g, b) = (clampedB, t, p)
        case 1: (r, g, b) = (q, clampedB, p)
        case 2: (r, g, b) = (p, clampedB, t)
        case 3: (r, g, b) = (p, q, clampedB)
        case 4: (r, g, b) = (t, p, clampedB)
        default: (r, g, b) = (clampedB, p, q)
        }

        return fromRGB(red: r, green: g, blue: b, alpha: alpha)
    }

    /// 将 `0.0...1.0` 范围的 RGB 浮点数四舍五入打包成 24 位 `0xRRGGBB` 颜色规格。
    static func fromRGB(
        red: Double,
        green: Double,
        blue: Double,
        alpha: Double = 1.0
    ) -> ThemeColorSpec {
        let rByte = UInt32((min(max(red, 0.0), 1.0) * 255.0).rounded())
        let gByte = UInt32((min(max(green, 0.0), 1.0) * 255.0).rounded())
        let bByte = UInt32((min(max(blue, 0.0), 1.0) * 255.0).rounded())
        let packed = (rByte << 16) | (gByte << 8) | bByte
        return ThemeColorSpec(hex: packed, alpha: alpha)
    }

    /// 内部浮点 Source-Over 合成，保留双精度小数以供对比度计算。
    private static func blendChannels(
        foreground: ThemeColorSpec,
        over background: ThemeColorSpec
    ) -> (red: Double, green: Double, blue: Double) {
        let a = foreground.alpha
        let invA = 1.0 - a
        return (
            red: foreground.red * a + background.red * invA,
            green: foreground.green * a + background.green * invA,
            blue: foreground.blue * a + background.blue * invA
        )
    }

    /// WCAG 2.1 单通道线性化与加权相对亮度计算。
    private static func relativeLuminance(red: Double, green: Double, blue: Double) -> Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }
}

/// 方案 B 完整单套主题色板：集中描述从画布海拔、品牌主蓝拆分、文字梯度、分割线到语义色与气泡的全部真值。
///
/// 批次 B1 先在此处固化浅色（`.light`）、深色 OLED（`.darkOLED`）与深蓝着墨（`.darkTinted`）三套完整色板，
/// 既有页面仍继续使用 `Tokens.swift` 中的旧静态色值，确保 B1 零页面视觉变动。
struct ThemePalette: Equatable, Sendable {
    // MARK: - 海拔梯度（L0 → L0.5 → L1 → L2 → L3）

    /// L0 主画布底色（浅 `#FFFFFF` / OLED `#000000` / Tinted `#18232E`）。
    let background: ThemeColorSpec
    /// L0-Grouped 分组列表页底色（浅 `#EFEFF4` / OLED `#000000` / Tinted `#18232E`）。
    let groupedBackground: ThemeColorSpec
    /// L0.5 行内输入槽与按压凹陷底（浅 `#F2F2F7` / OLED `#0F0F0F` / Tinted `#131D26`）。
    let inputSurface: ThemeColorSpec
    /// L1 分组卡片与主要内容表面（浅 `#FFFFFF` / OLED `#1C1C1D` / Tinted `#213040`）。
    let card: ThemeColorSpec
    /// L1-Subtle 浅色普通页兼容灰卡（浅 `#F8F8F8`；深色沿用 L1 卡片色 `#1C1C1D` / `#213040`）。
    let cardSubtle: ThemeColorSpec
    /// L3 模态卡片与弹窗分组表面（浅 `#FFFFFF` / OLED `#2C2C2E` / Tinted `#2B3E52`）。
    let elevatedSurface: ThemeColorSpec
    /// L2 悬浮菜单与 Toast 半透明面板底（配合无障碍降级不透明兜底）。
    let floatingSurface: ThemeColorSpec
    /// 弹窗、查词面板、长按菜单背景压暗遮罩。
    let scrim: ThemeColorSpec

    // MARK: - 品牌拆分（C1 裁决：按钮底与强调字解耦）

    /// 主按钮与选中胶囊填充蓝：三主题统一守住 `#007AFF`，确保白字对比度 ≥ `4.02:1`。
    let primaryFill: ThemeColorSpec
    /// 文字链接与选中图标强调色：浅 `#007AFF` / OLED `#3E88F7` / Tinted `#2EA6FF`，保障暗底 AA ≥ `4.5:1`。
    let accentText: ThemeColorSpec
    /// 主按钮前景色（全主题纯白 `#FFFFFF`）。
    let onPrimary: ThemeColorSpec
    /// 弱强调蓝底（选中态胶囊、图标浅底衬）。
    let surfaceBlue: ThemeColorSpec

    // MARK: - 文字梯度（T1 → T2 → T3 → Disabled）

    /// T1 标题与正文主色（浅 `#131313` 柔和护眼；深色纯白 `#FFFFFF`）。
    let textPrimary: ThemeColorSpec
    /// T2 副标题、时间与说明文字：三主题在 L0/L1/L3 及分组底上全部通过 WCAG AA（≥ `4.5:1`）。
    let textSecondary: ThemeColorSpec
    /// T3 弱提示、分组注记与辅助图标中性灰（去除旧版冷绿偏色）。
    let textTertiary: ThemeColorSpec
    /// 显式禁用态极弱灰（承接旧 `textSecondary` 的禁用语义，不再与可读次文混用）。
    let textDisabled: ThemeColorSpec

    // MARK: - 分割与描边

    /// 列表与导航物理 1px 分隔线（需搭配 `Tokens.Separator.hairlineWidth(displayScale:)` 使用）。
    let separator: ThemeColorSpec
    /// 柔和卡片描边（1pt），保持与 `separator` 的语义分离。
    let border: ThemeColorSpec

    // MARK: - 语义色

    /// 正向、答对、完成语义绿（深色/着墨提亮至 `#48C762` 稳过暗底 AA）。
    let success: ThemeColorSpec
    /// 破坏、错题、失败降眩光红（OLED `#EB5545`、Tinted `#FF6767`，避免纯红在暗底刺眼）。
    let error: ThemeColorSpec
    /// 警告提示橙。
    let warning: ThemeColorSpec

    // MARK: - 聊天气泡预留（B3 批次消费）

    /// AI 接收气泡底色。
    let incomingBubble: ThemeColorSpec
    /// 用户发出气泡同色相微渐变起始色。
    let outgoingBubbleStart: ThemeColorSpec
    /// 用户发出气泡同色相微渐变结束色。
    let outgoingBubbleEnd: ThemeColorSpec

    /// 浅色主题色板（Day）。
    ///
    /// 注：`textSecondary` 定为 `#6C6C70`（较 `#6D6D72` 仅加深 1 个色阶），
    /// 使其在 `#FFFFFF`（5.23:1）、`#F8F8F8`（4.92:1）与分组灰底 `#EFEFF4`（4.56:1）上全部稳过 WCAG AA。
    static let light = ThemePalette(
        background: ThemeColorSpec(hex: 0xFFFFFF),
        groupedBackground: ThemeColorSpec(hex: 0xEFEFF4),
        inputSurface: ThemeColorSpec(hex: 0xF2F2F7),
        card: ThemeColorSpec(hex: 0xFFFFFF),
        cardSubtle: ThemeColorSpec(hex: 0xF8F8F8),
        elevatedSurface: ThemeColorSpec(hex: 0xFFFFFF),
        floatingSurface: ThemeColorSpec(hex: 0xF9F9F9, alpha: 0.88),
        scrim: ThemeColorSpec(hex: 0x000A26, alpha: 0.20),
        primaryFill: ThemeColorSpec(hex: 0x007AFF),
        accentText: ThemeColorSpec(hex: 0x007AFF),
        onPrimary: ThemeColorSpec(hex: 0xFFFFFF),
        surfaceBlue: ThemeColorSpec(hex: 0xE6F2FF),
        textPrimary: ThemeColorSpec(hex: 0x131313),
        textSecondary: ThemeColorSpec(hex: 0x6C6C70),
        textTertiary: ThemeColorSpec(hex: 0x8E8E93),
        textDisabled: ThemeColorSpec(hex: 0xC8C8CE),
        separator: ThemeColorSpec(hex: 0xC8C7CC, alpha: 0.60),
        border: ThemeColorSpec(hex: 0xF2F2F2),
        success: ThemeColorSpec(hex: 0x38AD49),
        error: ThemeColorSpec(hex: 0xD53F36),
        warning: ThemeColorSpec(hex: 0xFF9500),
        incomingBubble: ThemeColorSpec(hex: 0xF1F1F4),
        outgoingBubbleStart: ThemeColorSpec(hex: 0x007AFF),
        outgoingBubbleEnd: ThemeColorSpec(hex: 0x007AFF)
    )

    /// 深色纯黑 OLED 主题色板（Night）：构建 L0 `#000000` → L0.5 `#0F0F0F` → L1 `#1C1C1D` → L2 `#252525` → L3 `#2C2C2E` 阶梯。
    static let darkOLED = ThemePalette(
        background: ThemeColorSpec(hex: 0x000000),
        groupedBackground: ThemeColorSpec(hex: 0x000000),
        inputSurface: ThemeColorSpec(hex: 0x0F0F0F),
        card: ThemeColorSpec(hex: 0x1C1C1D),
        cardSubtle: ThemeColorSpec(hex: 0x1C1C1D),
        elevatedSurface: ThemeColorSpec(hex: 0x2C2C2E),
        floatingSurface: ThemeColorSpec(hex: 0x252525, alpha: 0.88),
        scrim: ThemeColorSpec(hex: 0x000000, alpha: 0.60),
        primaryFill: ThemeColorSpec(hex: 0x007AFF),
        accentText: ThemeColorSpec(hex: 0x3E88F7),
        onPrimary: ThemeColorSpec(hex: 0xFFFFFF),
        surfaceBlue: ThemeColorSpec(hex: 0x00254D),
        textPrimary: ThemeColorSpec(hex: 0xFFFFFF),
        textSecondary: ThemeColorSpec(hex: 0x98989E),
        textTertiary: ThemeColorSpec(hex: 0x8D8E93),
        textDisabled: ThemeColorSpec(hex: 0x4D4D4D),
        separator: ThemeColorSpec(hex: 0x545458, alpha: 0.55),
        border: ThemeColorSpec(hex: 0x2C2C2E),
        success: ThemeColorSpec(hex: 0x48C762),
        error: ThemeColorSpec(hex: 0xEB5545),
        warning: ThemeColorSpec(hex: 0xFF9F0A),
        incomingBubble: ThemeColorSpec(hex: 0x1D1D1D),
        outgoingBubbleStart: ThemeColorSpec(hex: 0x1C88FF),
        outgoingBubbleEnd: ThemeColorSpec(hex: 0x007AFF)
    )

    /// 深蓝着墨主题色板（Night Tinted）：以 `#2EA6FF` 为 HSB 派生基准。
    ///
    /// 注：参考设计原生的 `#DBF5FF @ 50%` 合成到 `#213040` 卡上仅 `4.18:1`（未达 AA），
    /// 此处收敛为同色相实色蓝灰 `#92ACC4`，在 `#18232E`（6.76:1）、`#213040`（5.71:1）、
    /// `#2B3E52`（4.66:1）三层海拔上全部稳过 WCAG AA。
    static let darkTinted = ThemePalette(
        background: ThemeColorSpec(hex: 0x18232E),
        groupedBackground: ThemeColorSpec(hex: 0x18232E),
        inputSurface: ThemeColorSpec(hex: 0x131D26),
        card: ThemeColorSpec(hex: 0x213040),
        cardSubtle: ThemeColorSpec(hex: 0x213040),
        elevatedSurface: ThemeColorSpec(hex: 0x2B3E52),
        floatingSurface: ThemeColorSpec(hex: 0x213040, alpha: 0.90),
        scrim: ThemeColorSpec(hex: 0x081018, alpha: 0.60),
        primaryFill: ThemeColorSpec(hex: 0x007AFF),
        accentText: ThemeColorSpec(hex: 0x2EA6FF),
        onPrimary: ThemeColorSpec(hex: 0xFFFFFF),
        surfaceBlue: ThemeColorSpec(hex: 0x1E3A58),
        textPrimary: ThemeColorSpec(hex: 0xFFFFFF),
        textSecondary: ThemeColorSpec(hex: 0x92ACC4),
        textTertiary: ThemeColorSpec(hex: 0x83898F),
        textDisabled: ThemeColorSpec(hex: 0x536577),
        separator: ThemeColorSpec(hex: 0x384657),
        border: ThemeColorSpec(hex: 0x384657),
        success: ThemeColorSpec(hex: 0x48C762),
        error: ThemeColorSpec(hex: 0xFF6767),
        warning: ThemeColorSpec(hex: 0xFF9F0A),
        incomingBubble: ThemeColorSpec(hex: 0x213040),
        outgoingBubbleStart: ThemeColorSpec(hex: 0x2EA6FF),
        outgoingBubbleEnd: ThemeColorSpec(hex: 0x007AFF)
    )

    /// 按主题枚举返回对应色板，作为后续业务层取色的单一入口。
    static func palette(for theme: AppTheme) -> ThemePalette {
        switch theme {
        case .light:
            return .light
        case .darkOLED:
            return .darkOLED
        case .darkTinted:
            return .darkTinted
        }
    }
}

/// 方案 B 颜色派生与自适应对比度保护工具集（对应设计规范第 1.3 节与第 1.4 节）。
///
/// 全部使用 Swift 纯函数编写，不依赖私有 API，也无全局可变状态，可直接被单元测试确定性验证。
enum ThemeColorDerivation {
    /// 深蓝着墨（Night Tinted）HSB 乘数派生的默认基准强调色 `#2EA6FF`。
    static let nightTintedBaseAccent = ThemeColorSpec(hex: 0x2EA6FF)

    /// 浅色主题强调色亮度压暗触发阈值：感知亮度超过 `0.705` 时压暗防发白看不清。
    static let lightAccentMaxLightness: Double = 0.705
    /// 浅色主题触发压暗后的明度上限（`min(B, 0.60)`）。
    static let lightAccentClampedBrightness: Double = 0.60
    /// 浅色主题触发压暗后的饱和度补偿系数（`S × 1.1`，上限 `1.0`）。
    static let lightAccentSaturationBoost: Double = 1.1

    /// 深色主题非单色强调色的最低明度下限（`max(B, 0.55)`），防止过暗融入黑底。
    static let darkAccentMinBrightness: Double = 0.55
    /// 判定是否为“单色（黑/白/灰）”的饱和度阈值。
    static let monochromeSaturationEpsilon: Double = 0.001

    /// 气泡前景自动切换为深色文字（`#000000`）的平均感知亮度阈值（浅色 `> 0.705`，深色 `> 0.735`）。
    static let lightBubbleDarkTextThreshold: Double = 0.705
    static let darkBubbleDarkTextThreshold: Double = 0.735

    /// Night Tinted 基准强调色经 HSB 乘数派生出的 7 个核心参考色值集合。
    struct NightTintedDerivedSpecs: Equatable, Sendable {
        /// 底层画布 `H×1.024, S×0.573, B×0.18`（基准 `#2EA6FF` 实得 `#18232E`）。
        let background: ThemeColorSpec
        /// 卡片/导航/Tab 底 `H×1.024, S×0.585, B×0.25`（实得 `#213040`）。
        let card: ThemeColorSpec
        /// 按压高亮 `H×1.030, S×0.585, B×0.12`（实得 `#10171F`）。
        let selection: ThemeColorSpec
        /// 分割线 `H×1.033, S×0.426, B×0.34`（实得 `#384657`）。
        let separator: ThemeColorSpec
        /// 参考次文基底 `H×0.956, S×0.170, B×1.00 @ 50%`（实得 `#DBF5FF @ 50%`）。
        let secondaryTextBase: ThemeColorSpec
        /// 分组头/弱文字 `H×1.019, S×0.097, B×0.56`（实得 `#83898F`）。
        let tertiaryText: ThemeColorSpec
        /// 输入框内底 `H×1.020, S×0.609, B×0.15`（实得 `#131D26`）。
        let inputSurface: ThemeColorSpec
    }

    /// 气泡文字前景色自动反色判定结果（供 B3 聊天页气泡渲染消费）。
    struct BubbleForegroundStyle: Equatable, Sendable {
        /// 主文字颜色（亮气泡配 `#000000`，暗气泡配 `#FFFFFF`）。
        let primaryText: ThemeColorSpec
        /// 次要文字/时间戳颜色（亮气泡配 `#000000 @ 50%`，暗气泡配 `#FFFFFF @ 65%`）。
        let secondaryText: ThemeColorSpec
        /// 是否切换为深色文字，便于视图层或单元测试直接断言。
        let usesDarkText: Bool
    }

    /// 按给定的 HSB 乘数从基准色派生目标色，各分量结果安全钳制在 `0.0...1.0`。
    static func deriveByHSBMultipliers(
        from base: ThemeColorSpec,
        hueMultiplier: Double,
        saturationMultiplier: Double,
        brightnessMultiplier: Double,
        alpha: Double = 1.0
    ) -> ThemeColorSpec {
        let baseHSB = base.hsb
        return ThemeColorSpec.fromHSB(
            hue: baseHSB.hue * hueMultiplier,
            saturation: baseHSB.saturation * saturationMultiplier,
            brightness: baseHSB.brightness * brightnessMultiplier,
            alpha: alpha
        )
    }

    /// 以单一强调色（默认 `#2EA6FF`）派生完整的 Night Tinted 7 个核心参考色。
    static func deriveNightTintedSpecs(
        from accent: ThemeColorSpec = nightTintedBaseAccent
    ) -> NightTintedDerivedSpecs {
        NightTintedDerivedSpecs(
            background: deriveByHSBMultipliers(
                from: accent,
                hueMultiplier: 1.024,
                saturationMultiplier: 0.573,
                brightnessMultiplier: 0.18
            ),
            card: deriveByHSBMultipliers(
                from: accent,
                hueMultiplier: 1.024,
                saturationMultiplier: 0.585,
                brightnessMultiplier: 0.25
            ),
            selection: deriveByHSBMultipliers(
                from: accent,
                hueMultiplier: 1.030,
                saturationMultiplier: 0.585,
                brightnessMultiplier: 0.12
            ),
            separator: deriveByHSBMultipliers(
                from: accent,
                hueMultiplier: 1.033,
                saturationMultiplier: 0.426,
                brightnessMultiplier: 0.34
            ),
            secondaryTextBase: deriveByHSBMultipliers(
                from: accent,
                hueMultiplier: 0.956,
                saturationMultiplier: 0.170,
                brightnessMultiplier: 1.00,
                alpha: 0.50
            ),
            tertiaryText: deriveByHSBMultipliers(
                from: accent,
                hueMultiplier: 1.019,
                saturationMultiplier: 0.097,
                brightnessMultiplier: 0.56
            ),
            inputSurface: deriveByHSBMultipliers(
                from: accent,
                hueMultiplier: 1.020,
                saturationMultiplier: 0.609,
                brightnessMultiplier: 0.15
            )
        )
    }

    /// 浅色主题强调色亮度钳制（规范 1.4 节）：
    /// 当强调色感知亮度 `> 0.705`（过浅、贴近白底）时，把 HSB 明度压至 `min(B, 0.60)` 并提高饱和度 `S × 1.1`；
    /// 未超限时原样返回，避免破坏原本合规的品牌蓝。
    static func clampAccentForLightTheme(_ accent: ThemeColorSpec) -> ThemeColorSpec {
        guard accent.perceivedLightness > lightAccentMaxLightness else {
            return accent
        }
        let hsb = accent.hsb
        return ThemeColorSpec.fromHSB(
            hue: hsb.hue,
            saturation: min(hsb.saturation * lightAccentSaturationBoost, 1.0),
            brightness: min(hsb.brightness, lightAccentClampedBrightness),
            alpha: accent.alpha
        )
    }

    /// 深色主题强调色亮度钳制（规范 1.4 节）：
    /// 对非单色（`saturation > 0.001`）且明度偏暗的强调色，强制抬升至 `max(B, 0.55)`；
    /// 黑白灰单色或已足够明亮的彩色原样返回。
    static func clampAccentForDarkTheme(_ accent: ThemeColorSpec) -> ThemeColorSpec {
        let hsb = accent.hsb
        guard hsb.saturation > monochromeSaturationEpsilon,
              hsb.brightness < darkAccentMinBrightness else {
            return accent
        }
        return ThemeColorSpec.fromHSB(
            hue: hsb.hue,
            saturation: hsb.saturation,
            brightness: darkAccentMinBrightness,
            alpha: accent.alpha
        )
    }

    /// 根据气泡背景色（支持单色或渐变起止色数组）的平均感知亮度自动选择深字或白字（规范 1.4 节）：
    /// - 浅色主题下平均亮度 `> 0.705` 用黑字 `#000000`，否则用白字 `#FFFFFF` + 次文 `#FFFFFF @ 65%`；
    /// - 深色主题下平均亮度 `> 0.735` 用黑字 `#000000`，否则用白字 `#FFFFFF` + 次文 `#FFFFFF @ 65%`。
    static func bubbleForegroundStyle(
        forBubbleColors colors: [ThemeColorSpec],
        isDarkTheme: Bool
    ) -> BubbleForegroundStyle {
        let averageLightness: Double
        if colors.isEmpty {
            averageLightness = isDarkTheme ? 0.0 : 1.0
        } else {
            let total = colors.reduce(0.0) { $0 + $1.perceivedLightness }
            averageLightness = total / Double(colors.count)
        }

        let threshold = isDarkTheme ? darkBubbleDarkTextThreshold : lightBubbleDarkTextThreshold
        if averageLightness > threshold {
            return BubbleForegroundStyle(
                primaryText: ThemeColorSpec(hex: 0x000000),
                secondaryText: ThemeColorSpec(hex: 0x000000, alpha: 0.50),
                usesDarkText: true
            )
        } else {
            return BubbleForegroundStyle(
                primaryText: ThemeColorSpec(hex: 0xFFFFFF),
                secondaryText: ThemeColorSpec(hex: 0xFFFFFF, alpha: 0.65),
                usesDarkText: false
            )
        }
    }
}

// MARK: - SwiftUI Environment 预留骨架（B1 不在页面消费，留 B2 接管根视图注入）

/// SwiftUI 环境键：用于在视图树中向下透传当前激活的三主题枚举。
/// 使用经典 `EnvironmentKey` 协议写法而非 `@Entry` 宏，确保在 Swift 5 / iOS 16 及各版本 Xcode 下稳定编译。
private struct AppThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppTheme = .light
}

private struct AppThemeOverrideKey: EnvironmentKey {
    static let defaultValue: AppTheme? = nil
}

extension EnvironmentValues {
    /// 当前视图树生效的方案 B 主题（默认值 `.light`；批次 B1 仅预留骨架，B2 接入根容器切换）。
    /// 未注入覆盖值时跟随当前视图的系统外观，预览和独立导航宿主也使用同一套色板。
    var appPalette: ThemePalette {
        (appThemeOverride ?? (colorScheme == .dark ? .darkOLED : .light)).palette
    }

    var appThemeOverride: AppTheme? {
        get { self[AppThemeOverrideKey.self] }
        set { self[AppThemeOverrideKey.self] = newValue }
    }

    var appTheme: AppTheme {
        get { self[AppThemeEnvironmentKey.self] }
        set { self[AppThemeEnvironmentKey.self] = newValue }
    }
}

// MARK: - Tokens 命名空间增量扩展（零干扰既有 Speaker 令牌与静态正则守卫）

extension Tokens {
    /// 方案 B 三主题色板统一查询入口：可通过 `Tokens.Theme.palette(for:)` 获取浅色 / OLED / 深蓝着墨完整色板。
    enum Theme {
        static func palette(for theme: AppTheme) -> ThemePalette {
            ThemePalette.palette(for: theme)
        }
    }
}

extension Tokens.Colors {
    // 以下 9 个成员均为方案 B 批次 B1 的纯增量语义令牌：
    // 1. 写在 `ThemePalette.swift` 并使用 `resolvedDynamic(light:dark:)`，不修改 `Tokens.swift` 中的 10 对既有 Speaker 色值，
    //    确保既有页面视觉 100% 不变且 `Scripts/validate_scaffold.py` 静态校验完全通过；
    // 2. 默认按系统明暗外观在 `ThemePalette.light` 与 `ThemePalette.darkOLED` 间动态解析，
    //    需要支持第三套 `.darkTinted` 深蓝着墨时，由页面通过 `Tokens.Theme.palette(for: appTheme)` 读取。

    /// L0-Grouped 分组页底色（浅 `#EFEFF4` / OLED `#000000`）。
    static let groupedBackground = resolvedDynamic(
        light: ThemePalette.light.groupedBackground,
        dark: ThemePalette.darkOLED.groupedBackground
    )

    /// L3 模态卡片与弹窗分组表面（浅 `#FFFFFF` / OLED `#2C2C2E`）。
    static let elevatedSurface = resolvedDynamic(
        light: ThemePalette.light.elevatedSurface,
        dark: ThemePalette.darkOLED.elevatedSurface
    )

    /// L2 悬浮菜单与 Toast 面板半透明底色（浅 `#F9F9F9 @ 88%` / OLED `#252525 @ 88%`）。
    static let floatingSurface = resolvedDynamic(
        light: ThemePalette.light.floatingSurface,
        dark: ThemePalette.darkOLED.floatingSurface
    )

    /// L0.5 行内输入槽与按压凹陷底色（浅 `#F2F2F7` / OLED `#0F0F0F`）。
    static let inputSurface = resolvedDynamic(
        light: ThemePalette.light.inputSurface,
        dark: ThemePalette.darkOLED.inputSurface
    )

    /// 弹窗、查词面板、长按菜单背景压暗遮罩（浅 `#000A26 @ 20%` / OLED `#000000 @ 60%`）。
    static let scrim = resolvedDynamic(
        light: ThemePalette.light.scrim,
        dark: ThemePalette.darkOLED.scrim
    )

    /// C1 拆分后的主按钮与选中胶囊填充蓝（明暗统一 `#007AFF`，守住白字 ≥ `4.02:1`）。
    static let primaryFill = resolvedDynamic(
        light: ThemePalette.light.primaryFill,
        dark: ThemePalette.darkOLED.primaryFill
    )

    /// C1 拆分后的文字链接与选中图标强调色（浅 `#007AFF` / OLED `#3E88F7`）。
    static let accentText = resolvedDynamic(
        light: ThemePalette.light.accentText,
        dark: ThemePalette.darkOLED.accentText
    )

    /// 列表与导航物理 1px 分隔线语义色（浅 `#C8C7CC @ 60%` / OLED `#545458 @ 55%`）。
    static let separator = resolvedDynamic(
        light: ThemePalette.light.separator,
        dark: ThemePalette.darkOLED.separator
    )

    /// 显式禁用态极弱灰（浅 `#C8C8CE` / OLED `#4D4D4D`），与可读次文 `textSecondary` 彻底分离。
    static let textDisabled = resolvedDynamic(
        light: ThemePalette.light.textDisabled,
        dark: ThemePalette.darkOLED.textDisabled
    )

    /// 将浅色与深色 `ThemeColorSpec` 包装为动态 `Color`，跟随系统浅色/深色外观实时解析。
    private static func resolvedDynamic(light: ThemeColorSpec, dark: ThemeColorSpec) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark.uiColor : light.uiColor
        })
    }
}

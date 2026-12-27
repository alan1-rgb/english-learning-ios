import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 方案 B 批次 B1（令牌层基础）确定性单元测试与 WCAG 2.1 对比度守卫。
///
/// 覆盖计划第 4 章规定的 5 组核心守卫：
/// - G1：三主题主按钮填充蓝（`primaryFill = #007AFF`）配纯白字 `onPrimary` 稳守 `≥ 4.02:1`，防误用高亮蓝作按钮底；
/// - G2：三主题次要文字 `textSecondary` 在 L0 画布、L0-Grouped 分组底、L1 卡片及 L3 模态卡全层级通过 WCAG AA（`≥ 4.5:1`）；
/// - G3：三主题主文 `textPrimary` 在各海拔底面上通过 WCAG AAA（`≥ 7.0:1`），深色/着墨链接色 `accentText` 双底通过 AA；
/// - G4：深色/着墨语义色 `error`、`success` 在主画布与卡片双底上通过 AA（`≥ 4.5:1`）；
/// - G5：验证 B1 绝对红线——既有 Speaker 10 对颜色与 `Radius(16/12/18)` 零变动，同时校验物理 1px 线宽、
///       Night Tinted HSB 乘数派生公式与 1.4 节亮度钳制/气泡前景反色保护。
final class ThemeTokensContrastTests: XCTestCase {
    // MARK: - 玻璃表面文字对比度

    /// 内容卡片和聊天气泡使用不同的底色与前景色，要分开验证，避免一类通过就漏掉另一类。
    /// 内容玻璃既要检查着墨后的渐变色，也要检查降低透明度时使用的纯色底。
    func testContentGlassTextContrastAcrossThemesAndGradientStops() {
        for theme in AppTheme.allCases {
            let palette = theme.palette
            let alpha = GlassSurfacePolicy.defaultTintAlpha(for: theme.preferredColorScheme)
            for role in GlassContentRole.allCases {
                let stops = role.gradientStops(in: palette, tintAlpha: alpha)
                // 渐变端点可能与降级底色相同。给每个采样位置单独命名，失败时就能看出是哪条渲染路径。
                let samples = stops.enumerated().map { ("渐变色标 \($0.offset)", $0.element) }
                for (position, surface) in samples + [("不透明底色", role.base(in: palette))] {
                    let context = "\(theme) / \(role) / \(position) / \(surface.hex)"
                    XCTAssertEqual(surface.alpha, 1, context)
                    XCTAssertGreaterThanOrEqual(palette.textPrimary.contrastRatio(over: surface), 7, context)
                    XCTAssertGreaterThanOrEqual(palette.textSecondary.contrastRatio(over: surface), 4.5, context)
                }
            }
        }
    }

    /// 气泡文字守卫覆盖渐变端点和中点；平均亮度不能替代最差位置的实际对比度。
    func testOutgoingBubbleGradientAndSecondaryTextPassWCAGAA() {
        for theme in AppTheme.allCases {
            let palette = Tokens.Theme.palette(for: theme)
            let foreground = ChatBubbleSurface.outgoingForeground(palette: palette)
            let start = palette.outgoingBubbleStart
            let end = palette.outgoingBubbleEnd
            let midpoint = ThemeColorSpec.fromRGB(
                red: (start.red + end.red) / 2,
                green: (start.green + end.green) / 2,
                blue: (start.blue + end.blue) / 2
            )
            for background in [start, midpoint, end] {
                XCTAssertGreaterThanOrEqual(
                    foreground.contrastRatio(over: background), 4.5,
                    "主题 \(theme.rawValue) 发出气泡渐变最差点必须达到 4.5:1"
                )
            }
            XCTAssertGreaterThanOrEqual(
                palette.textSecondary.contrastRatio(over: palette.incomingBubble), 4.5,
                "主题 \(theme.rawValue) 接收气泡时间文字必须达到 4.5:1"
            )
        }
    }

    // MARK: - G1：主按钮填充蓝与白字对比度守卫

    func testG1PrimaryFillWhiteTextContrastAcrossAllThemes() {
        // 遍历全部 3 套主题，确保主按钮底色统一守住 #007AFF，绝不误用高亮蓝作白字按钮底。
        for theme in AppTheme.allCases {
            let palette = Tokens.Theme.palette(for: theme)
            XCTAssertEqual(
                palette.primaryFill.hex, 0x007AFF,
                "主题 \(theme.rawValue) 的 primaryFill 必须固定为 #007AFF 以守住白字按钮对比度"
            )
            XCTAssertEqual(
                palette.onPrimary.hex, 0xFFFFFF,
                "主题 \(theme.rawValue) 的 onPrimary 必须为纯白 #FFFFFF"
            )

            // 精确实测值约为 4.01698:1，四舍五入至两位小数为 4.02:1。
            let ratio = palette.onPrimary.contrastRatio(over: palette.primaryFill)
            let roundedTwoDecimals = (ratio * 100.0).rounded() / 100.0
            XCTAssertGreaterThanOrEqual(
                ratio, 4.015,
                "主题 \(theme.rawValue) 主按钮白字原始对比度必须 ≥ 4.015，实际为 \(ratio)"
            )
            XCTAssertGreaterThanOrEqual(
                roundedTwoDecimals, 4.02,
                "主题 \(theme.rawValue) 主按钮白字两位小数对比度必须 ≥ 4.02，实际为 \(roundedTwoDecimals)"
            )
        }

        // 反向守卫：确认高亮度蓝（OLED #3E88F7、Day #0088FF、Tinted #2EA6FF）配白字均低于 4.0:1，
        // 证明 C1 拆分 primaryFill 与 accentText 的必要性。
        let white = ThemeColorSpec(hex: 0xFFFFFF)
        XCTAssertLessThan(white.contrastRatio(over: ThemeColorSpec(hex: 0x3E88F7)), 4.0)
        XCTAssertLessThan(white.contrastRatio(over: ThemeColorSpec(hex: 0x0088FF)), 4.0)
        XCTAssertLessThan(white.contrastRatio(over: ThemeColorSpec(hex: 0x2EA6FF)), 4.0)
    }

    // MARK: - G2a / G2b / G2c：三主题次要文字全层级 WCAG AA 守卫

    func testG2aLightSecondaryTextPassesWCAGAAOnAllSurfaces() {
        let light = ThemePalette.light
        XCTAssertEqual(light.textSecondary.hex, 0x6C6C70)

        // 浅色主题下次文必须同时覆盖纯白主画布、白卡、兼容灰卡（#F8F8F8）和分组灰底（#EFEFF4）。
        let surfaces: [(name: String, spec: ThemeColorSpec)] = [
            ("background(#FFFFFF)", light.background),
            ("card(#FFFFFF)", light.card),
            ("cardSubtle(#F8F8F8)", light.cardSubtle),
            ("groupedBackground(#EFEFF4)", light.groupedBackground),
        ]
        for surface in surfaces {
            let ratio = light.textSecondary.contrastRatio(over: surface.spec)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                "浅色 textSecondary 在 \(surface.name) 上必须满足 WCAG AA（≥ 4.5:1），实际为 \(ratio)"
            )
        }
    }

    func testG2bDarkOLEDSecondaryTextPassesWCAGAAOnAllElevations() {
        let oled = ThemePalette.darkOLED
        XCTAssertEqual(oled.textSecondary.hex, 0x98989E)

        // 深色 OLED 次文必须覆盖 L0 纯黑底、L1 分组卡与 L3 模态卡。
        let surfaces: [(name: String, spec: ThemeColorSpec)] = [
            ("background(#000000)", oled.background),
            ("card(#1C1C1D)", oled.card),
            ("elevatedSurface(#2C2C2E)", oled.elevatedSurface),
        ]
        for surface in surfaces {
            let ratio = oled.textSecondary.contrastRatio(over: surface.spec)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                "深色 OLED textSecondary 在 \(surface.name) 上必须满足 WCAG AA（≥ 4.5:1），实际为 \(ratio)"
            )
        }
    }

    func testG2cDarkTintedSecondaryTextPassesWCAGAAOnAllElevations() {
        let tinted = ThemePalette.darkTinted
        XCTAssertEqual(tinted.textSecondary.hex, 0x92ACC4)

        // 深蓝着墨次文必须覆盖 L0 深蓝底、L1 蓝灰卡与 L3 抬升卡。
        let surfaces: [(name: String, spec: ThemeColorSpec)] = [
            ("background(#18232E)", tinted.background),
            ("card(#213040)", tinted.card),
            ("elevatedSurface(#2B3E52)", tinted.elevatedSurface),
        ]
        for surface in surfaces {
            let ratio = tinted.textSecondary.contrastRatio(over: surface.spec)
            XCTAssertGreaterThanOrEqual(
                ratio, 4.5,
                "深蓝着墨 textSecondary 在 \(surface.name) 上必须满足 WCAG AA（≥ 4.5:1），实际为 \(ratio)"
            )
        }

        // 记录性反向验证：原生半透明 #DBF5FF @ 50% 在 #213040 卡片上仅约 4.18:1，无法通过 AA。
        let rawDerivedSecondary = ThemeColorDerivation.deriveNightTintedSpecs().secondaryTextBase
        XCTAssertLessThan(
            rawDerivedSecondary.contrastRatio(over: tinted.card),
            4.5,
            "验证设计决策：半透明派生次文 #DBF5FF@50% 在 #213040 上未达 AA，因此采用实色 #92ACC4"
        )
    }

    // MARK: - G3：主文 AAA 与暗底链接强调色 AA 守卫

    func testG3PrimaryTextPassesAAAAndDarkAccentTextPassesAA() {
        // 1. 全部 3 套主题的主文 textPrimary 在主画布、卡片、模态卡上必须达到 WCAG AAA（≥ 7.0:1）。
        for theme in AppTheme.allCases {
            let palette = ThemePalette.palette(for: theme)
            let surfaces: [(name: String, spec: ThemeColorSpec)] = [
                ("background", palette.background),
                ("groupedBackground", palette.groupedBackground),
                ("card", palette.card),
                ("elevatedSurface", palette.elevatedSurface),
            ]
            for surface in surfaces {
                let ratio = palette.textPrimary.contrastRatio(over: surface.spec)
                XCTAssertGreaterThanOrEqual(
                    ratio, 7.0,
                    "主题 \(theme.rawValue) textPrimary 在 \(surface.name) 上必须满足 WCAG AAA（≥ 7.0:1），实际为 \(ratio)"
                )
            }
        }

        // 2. 深色 OLED 与深蓝着墨的链接强调色 accentText 在主画布和卡片双底上必须达到 AA（≥ 4.5:1）。
        for theme in [AppTheme.darkOLED, AppTheme.darkTinted] {
            let palette = ThemePalette.palette(for: theme)
            let bgRatio = palette.accentText.contrastRatio(over: palette.background)
            let cardRatio = palette.accentText.contrastRatio(over: palette.card)
            XCTAssertGreaterThanOrEqual(
                bgRatio, 4.5,
                "主题 \(theme.rawValue) accentText 在 background 上必须 ≥ 4.5:1，实际为 \(bgRatio)"
            )
            XCTAssertGreaterThanOrEqual(
                cardRatio, 4.5,
                "主题 \(theme.rawValue) accentText 在 card 上必须 ≥ 4.5:1，实际为 \(cardRatio)"
            )
        }
    }

    // MARK: - G4：深色与深蓝着墨语义状态色双底 AA 守卫

    func testG4DarkAndTintedSemanticColorsPassAA() {
        for theme in [AppTheme.darkOLED, AppTheme.darkTinted] {
            let palette = ThemePalette.palette(for: theme)
            let semanticPairs: [(name: String, fg: ThemeColorSpec)] = [
                ("error", palette.error),
                ("success", palette.success),
            ]
            let surfaces: [(name: String, bg: ThemeColorSpec)] = [
                ("background", palette.background),
                ("card", palette.card),
            ]

            for semantic in semanticPairs {
                for surface in surfaces {
                    let ratio = semantic.fg.contrastRatio(over: surface.bg)
                    XCTAssertGreaterThanOrEqual(
                        ratio, 4.5,
                        "主题 \(theme.rawValue) 语义色 \(semantic.name) 在 \(surface.name) 上必须 ≥ 4.5:1，实际为 \(ratio)"
                    )
                }
            }
        }
    }

    // MARK: - G5：旧令牌零变动守卫、新增动态令牌与几何/1px 线宽校验

    func testG5LegacyTokensRemainUntouchedAndNewGeometryTokensAreExact() {
        // 1. 核对既有 10 对 Speaker 实测颜色在浅色/深色模式下逐项保持原值不变（B1 零页面视觉变动红线）。
        let expectedLegacyPairs: [(name: String, color: Color, lightHex: UInt32, darkHex: UInt32)] = [
            ("primary", Tokens.Colors.primary, 0x007AFF, 0x007AFF),
            ("background", Tokens.Colors.background, 0xFFFFFF, 0x131313),
            ("card", Tokens.Colors.card, 0xF8F8F8, 0x262626),
            ("surfaceBlue", Tokens.Colors.surfaceBlue, 0xE6F2FF, 0x00254D),
            ("textPrimary", Tokens.Colors.textPrimary, 0x131313, 0xFFFFFF),
            ("textSecondary", Tokens.Colors.textSecondary, 0xD7D7D7, 0x4C4C4C),
            ("onPrimary", Tokens.Colors.onPrimary, 0xFFFFFF, 0xFFFFFF),
            ("border", Tokens.Colors.border, 0xF2F2F2, 0x393939),
            ("success", Tokens.Colors.success, 0x38AD49, 0x38AD49),
            ("error", Tokens.Colors.error, 0xD53F36, 0xD53F36),
        ]
        for pair in expectedLegacyPairs {
            assertColor(pair.color, style: .light, matches: ThemeColorSpec(hex: pair.lightHex), label: "旧 \(pair.name) light")
            assertColor(pair.color, style: .dark, matches: ThemeColorSpec(hex: pair.darkHex), label: "旧 \(pair.name) dark")
        }

        // 2. 核对新增的 9 个 Tokens.Colors 语义令牌默认按浅色 / OLED 深色动态解析。
        let expectedNewDynamicPairs: [(name: String, color: Color, light: ThemeColorSpec, dark: ThemeColorSpec)] = [
            ("groupedBackground", Tokens.Colors.groupedBackground, ThemePalette.light.groupedBackground, ThemePalette.darkOLED.groupedBackground),
            ("elevatedSurface", Tokens.Colors.elevatedSurface, ThemePalette.light.elevatedSurface, ThemePalette.darkOLED.elevatedSurface),
            ("floatingSurface", Tokens.Colors.floatingSurface, ThemePalette.light.floatingSurface, ThemePalette.darkOLED.floatingSurface),
            ("inputSurface", Tokens.Colors.inputSurface, ThemePalette.light.inputSurface, ThemePalette.darkOLED.inputSurface),
            ("scrim", Tokens.Colors.scrim, ThemePalette.light.scrim, ThemePalette.darkOLED.scrim),
            ("primaryFill", Tokens.Colors.primaryFill, ThemePalette.light.primaryFill, ThemePalette.darkOLED.primaryFill),
            ("accentText", Tokens.Colors.accentText, ThemePalette.light.accentText, ThemePalette.darkOLED.accentText),
            ("separator", Tokens.Colors.separator, ThemePalette.light.separator, ThemePalette.darkOLED.separator),
            ("textDisabled", Tokens.Colors.textDisabled, ThemePalette.light.textDisabled, ThemePalette.darkOLED.textDisabled),
        ]
        for pair in expectedNewDynamicPairs {
            assertColor(pair.color, style: .light, matches: pair.light, label: "新增 \(pair.name) light")
            assertColor(pair.color, style: .dark, matches: pair.dark, label: "新增 \(pair.name) dark")
        }

        // 3. 核对既有圆角数值不变，且新增几何与物理 1px 线宽令牌精确。
        XCTAssertEqual(Tokens.Radius.card, 16)
        XCTAssertEqual(Tokens.Radius.button, 12)
        XCTAssertEqual(Tokens.Radius.bubble, 18)
        XCTAssertEqual(Tokens.Radius.floating, 24)
        XCTAssertEqual(Tokens.Radius.bubbleAuxiliary, 8)
        XCTAssertEqual(Tokens.Radius.bubbleTail, 6)
        XCTAssertEqual(Tokens.Radius.cornerStyle, .continuous)

        XCTAssertEqual(Tokens.Separator.hairlineWidth(displayScale: 2), 0.5, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Separator.hairlineWidth(displayScale: 3), 1.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Separator.hairlineWidth(displayScale: 1), 1.0, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Separator.hairlineWidth(displayScale: 0), 1.0, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Separator.hairlineWidth(displayScale: -2), 1.0, accuracy: 0.0001)
    }

    // MARK: - Night Tinted HSB 派生、1.4 自适应保护与环境骨架校验

    func testNightTintedHSBDerivationAndAdaptiveColorProtection() {
        // 1. 验证第 1.3 节 HSB 乘数公式从默认强调色 #2EA6FF 推导出的 7 个色值与色板完全一致。
        let derived = ThemeColorDerivation.deriveNightTintedSpecs()
        XCTAssertEqual(derived.background, ThemeColorSpec(hex: 0x18232E))
        XCTAssertEqual(derived.card, ThemeColorSpec(hex: 0x213040))
        XCTAssertEqual(derived.selection, ThemeColorSpec(hex: 0x10171F))
        XCTAssertEqual(derived.separator, ThemeColorSpec(hex: 0x384657))
        XCTAssertEqual(derived.secondaryTextBase, ThemeColorSpec(hex: 0xDBF5FF, alpha: 0.50))
        XCTAssertEqual(derived.tertiaryText, ThemeColorSpec(hex: 0x83898F))
        XCTAssertEqual(derived.inputSurface, ThemeColorSpec(hex: 0x131D26))

        // 核对推导结果与 ThemePalette.darkTinted 核心海拔令牌一致。
        XCTAssertEqual(derived.background, ThemePalette.darkTinted.background)
        XCTAssertEqual(derived.card, ThemePalette.darkTinted.card)
        XCTAssertEqual(derived.separator, ThemePalette.darkTinted.separator)
        XCTAssertEqual(derived.tertiaryText, ThemePalette.darkTinted.textTertiary)
        XCTAssertEqual(derived.inputSurface, ThemePalette.darkTinted.inputSurface)

        // 2. 验证第 1.4 节浅色强调色亮度钳制：高亮浅黄（lightness > 0.705）会被压暗至 B <= 0.60 且饱和度提高，
        //    而标准品牌蓝 #007AFF 未超阈值应原样保留。
        let brightYellow = ThemeColorSpec(hex: 0xFFE666)
        XCTAssertGreaterThan(brightYellow.perceivedLightness, ThemeColorDerivation.lightAccentMaxLightness)
        let clampedLight = ThemeColorDerivation.clampAccentForLightTheme(brightYellow)
        XCTAssertLessThanOrEqual(clampedLight.hsb.brightness, 0.605)
        XCTAssertGreaterThan(clampedLight.hsb.saturation, brightYellow.hsb.saturation)
        XCTAssertEqual(
            ThemeColorDerivation.clampAccentForLightTheme(ThemeColorSpec(hex: 0x007AFF)),
            ThemeColorSpec(hex: 0x007AFF)
        )

        // 3. 验证第 1.4 节深色强调色亮度钳制：过暗彩色（B < 0.55）会被提亮至 B >= 0.55，
        //    单色深灰（saturation == 0）保持原样不被强行改亮。
        let veryDarkBlue = ThemeColorSpec(hex: 0x0A2A4A)
        XCTAssertLessThan(veryDarkBlue.hsb.brightness, ThemeColorDerivation.darkAccentMinBrightness)
        let clampedDark = ThemeColorDerivation.clampAccentForDarkTheme(veryDarkBlue)
        XCTAssertEqual(clampedDark.hsb.brightness, 0.55, accuracy: 0.01)

        let darkGrayMonochrome = ThemeColorSpec(hex: 0x333333)
        XCTAssertEqual(ThemeColorDerivation.clampAccentForDarkTheme(darkGrayMonochrome), darkGrayMonochrome)

        // 4. 验证第 1.4 节气泡前景自动反色：浅色阈值 0.705、深色阈值 0.735。
        let lightGrayBubble = ThemeColorSpec(hex: 0xF1F1F4) // 亮气泡（感知亮度 ≈ 0.946）→ 黑字
        let lightBubbleStyle = ThemeColorDerivation.bubbleForegroundStyle(
            forBubbleColors: [lightGrayBubble],
            isDarkTheme: false
        )
        XCTAssertTrue(lightBubbleStyle.usesDarkText)
        XCTAssertEqual(lightBubbleStyle.primaryText, ThemeColorSpec(hex: 0x000000))

        let blueBubbleStyle = ThemeColorDerivation.bubbleForegroundStyle(
            forBubbleColors: [ThemePalette.darkOLED.outgoingBubbleStart, ThemePalette.darkOLED.outgoingBubbleEnd],
            isDarkTheme: true
        )
        XCTAssertFalse(blueBubbleStyle.usesDarkText)
        XCTAssertEqual(blueBubbleStyle.primaryText, ThemeColorSpec(hex: 0xFFFFFF))
        XCTAssertEqual(blueBubbleStyle.secondaryText, ThemeColorSpec(hex: 0xFFFFFF, alpha: 0.65))

        // 边界色（0xB8B8B8，感知亮度 ≈ 0.7216）：落在 0.705 与 0.735 之间，浅色用黑字、深色用白字。
        let boundaryBubble = ThemeColorSpec(hex: 0xB8B8B8)
        XCTAssertTrue(
            ThemeColorDerivation.bubbleForegroundStyle(forBubbleColors: [boundaryBubble], isDarkTheme: false).usesDarkText
        )
        XCTAssertFalse(
            ThemeColorDerivation.bubbleForegroundStyle(forBubbleColors: [boundaryBubble], isDarkTheme: true).usesDarkText
        )

        // 5. 验证 AppTheme 元数据与 EnvironmentValues 默认值。
        XCTAssertEqual(AppTheme.allCases, [.light, .darkOLED, .darkTinted])
        XCTAssertFalse(AppTheme.light.isDark)
        XCTAssertTrue(AppTheme.darkOLED.isDark)
        XCTAssertTrue(AppTheme.darkTinted.isDark)
        XCTAssertEqual(AppTheme.light.preferredColorScheme, .light)
        XCTAssertEqual(AppTheme.darkOLED.preferredColorScheme, .dark)
        XCTAssertEqual(AppTheme.darkTinted.preferredColorScheme, .dark)
        XCTAssertEqual(EnvironmentValues().appTheme, .light)
    }

    // MARK: - 颜色解析断言辅助

    /// 在指定浅色/深色 trait 下解析 `SwiftUI.Color` 的实际 RGBA 分量，并与期望的 `ThemeColorSpec` 比对。
    private func assertColor(
        _ color: Color,
        style: UIUserInterfaceStyle,
        matches expected: ThemeColorSpec,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        XCTAssertTrue(resolved.getRed(&r, green: &g, blue: &b, alpha: &a), "\(label) 无法提取 RGBA", file: file, line: line)
        XCTAssertEqual(Double(r), expected.red, accuracy: 0.005, "\(label) R 通道不匹配", file: file, line: line)
        XCTAssertEqual(Double(g), expected.green, accuracy: 0.005, "\(label) G 通道不匹配", file: file, line: line)
        XCTAssertEqual(Double(b), expected.blue, accuracy: 0.005, "\(label) B 通道不匹配", file: file, line: line)
        XCTAssertEqual(Double(a), expected.alpha, accuracy: 0.005, "\(label) Alpha 通道不匹配", file: file, line: line)
    }
}

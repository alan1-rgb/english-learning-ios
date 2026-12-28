import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 角色解析只用明确给定的输入，不依赖运行测试的模拟器版本、电量或热状态。
@MainActor
final class GlassContentSurfaceTests: XCTestCase {
    func testRolesKeepStableRadiusAndSeparateSearchBase() {
        XCTAssertEqual(GlassContentRole.card.radius, Tokens.Radius.card)
        XCTAssertEqual(GlassContentRole.settingsGroup.radius, Tokens.CompactList.cardRadius)
        XCTAssertEqual(GlassContentRole.fixedSearch.radius, Tokens.Radius.button)
        XCTAssertEqual(GlassContentRole.study.radius, Tokens.Radius.floating)
        XCTAssertEqual(GlassContentRole.study.radius(in: CGSize(width: 100, height: 20)), 10)
        XCTAssertEqual(GlassContentRole.fixedSearch.radius(in: CGSize(width: 80, height: 44)), Tokens.Radius.button)
        for theme in AppTheme.allCases {
            let palette = theme.palette
            for role in GlassContentRole.allCases {
                let search = [GlassContentRole.fixedSearch, .embeddedSearch, .searchEntry].contains(role)
                XCTAssertEqual(role.base(in: palette), search ? palette.inputSurface : palette.card)
            }
        }
    }

    /// 即使设置只有一行也不能逐组模糊；超宽、超高、超面积要分别验证，
    /// 否则某一项上限失效时，另两项可能恰好挡住错误。
    func testOnlyBoundedSearchAndOverviewCanUseFullMaterial() {
        for role in GlassContentRole.allCases {
            let eligible = role == .fixedSearch || role == .overview
            XCTAssertEqual(role.allowsMaterial(in: CGSize(width: 375, height: 44)), eligible)
            XCTAssertEqual(role.allowsMaterial(in: CGSize(width: 500, height: 320)), eligible)
            XCTAssertFalse(role.allowsMaterial(in: .zero))
            XCTAssertFalse(role.allowsMaterial(in: CGSize(width: 769, height: 44)))
            XCTAssertFalse(role.allowsMaterial(in: CGSize(width: 375, height: 361)))
            XCTAssertFalse(role.allowsMaterial(in: CGSize(width: 501, height: 320)))
            XCTAssertFalse(role.allowsMaterial(in: CGSize(width: 375, height: 8_000)))
        }
    }

    func testDisclosureCardStaysLightweightAcrossMaterialLimits() {
        // 分别检查宽、高和面积的临界尺寸。只有固定槽和概览在边界内能申请材质，
        // 详情卡即使短到足以放下完整材质，也只能沿用轻量边光或无障碍实底。
        for size in [CGSize(width: 768, height: 44), CGSize(width: 375, height: 360),
                     CGSize(width: 500, height: 320)] {
            XCTAssertTrue(GlassContentRole.fixedSearch.allowsMaterial(in: size))
            XCTAssertTrue(GlassContentRole.overview.allowsMaterial(in: size))
            XCTAssertFalse(GlassContentRole.card.allowsMaterial(in: size))
            XCTAssertEqual(GlassContentRole.card.radius(in: size), 16)
        }
        XCTAssertEqual(GlassContentRole.card.radius(in: CGSize(width: 320, height: 18)), 9)
        XCTAssertFalse(GlassFrameBudget.canSample(lowPower: true, thermal: .nominal))
        XCTAssertFalse(GlassFrameBudget.canSample(lowPower: false, thermal: .serious))
        XCTAssertFalse(GlassFrameBudget.canSample(lowPower: false, thermal: .critical))
    }

    func testAccessibilityAndOpaqueThresholdAlwaysWin() {
        for role in GlassContentRole.allCases {
            for native in [false, true] {
                XCTAssertEqual(role.mode(reduceTransparency: true, tintAlpha: 0.1, supportsLiquidGlass: native), .opaqueFallback)
                XCTAssertEqual(role.mode(reduceTransparency: false, tintAlpha: GlassSurfacePolicy.opaqueAlphaThreshold,
                                         supportsLiquidGlass: native), .opaqueFallback)
                let supported: GlassRenderMode = native ? .nativeLiquidGlass : .regularMaterial
                XCTAssertEqual(role.mode(reduceTransparency: false, tintAlpha: 0.1, supportsLiquidGlass: native),
                               role == .login ? .opaqueFallback : supported)
            }
        }
    }

    /// 白卡叠白色着墨不会产生明暗差。三套主题都要验证迎光端确实比背光端亮，
    /// 同时普通卡和搜索框仍然使用各自的语义底，不跟着设置组一起增加渐变。
    func testSettingsLightDirectionAndSharedTint() throws {
        for theme in AppTheme.allCases {
            let palette = theme.palette
            let alpha = GlassSurfacePolicy.defaultTintAlpha(for: theme.preferredColorScheme)
            let card = GlassContentRole.card.fill(in: palette, tintAlpha: alpha)
            let search = GlassContentRole.embeddedSearch.fill(in: palette, tintAlpha: alpha)
            XCTAssertNotEqual(card, search)
            XCTAssertEqual(GlassContentRole.card.gradientStops(in: palette, tintAlpha: alpha), [card])
            let stops = GlassContentRole.settingsGroup.gradientStops(in: palette, tintAlpha: alpha)
            XCTAssertTrue(stops.contains(card))
            let front = try XCTUnwrap(stops.first)
            let back = try XCTUnwrap(stops.last)
            XCTAssertGreaterThan(front.relativeLuminance, back.relativeLuminance)
        }
    }

    /// 模拟页面继承了根容器的采样源。用真实布局同步刷新背景，确认内容不会抢走
    /// 底栏唯一的弱引用；不启动截图、计时器，也不等待某一帧碰巧完成。
    func testContentLayoutDoesNotReplaceTabSurface() {
        let source = GlassBackdropSource()
        let tab = GlassSurfaceView(frame: .zero)
        source.surface = tab
        func content(expanded: Bool) -> some View {
            VStack(spacing: 0) {
                Color.clear.frame(height: 44).glassContentBackground(.fixedSearch)
                Color.clear.frame(height: 120).glassContentBackground(.settingsGroup)
                WordDetailDisclosureCard(title: "词形变化", isExpanded: .constant(expanded)) {
                    // 展开后超过 360pt 高度限制，模拟长正文把原卡撑高。
                    Color.clear.frame(height: 400)
                }
            }
            .environment(\.glassBackdrop, source)
        }
        let host = UIHostingController(rootView: content(expanded: false))
        for width: CGFloat in [375, 430] {
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: 850)
            for expanded in [false, true, false] {
                // 保持同一个宿主和底栏，检查开合两端以及收起后的采样源。
                host.rootView = content(expanded: expanded)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                XCTAssertTrue(source.surface === tab)
                XCTAssertFalse(tab.isRefreshing)
            }
        }
    }
}

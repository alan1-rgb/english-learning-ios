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
        let content = VStack(spacing: 0) {
            Color.clear.frame(height: 44).glassContentBackground(.fixedSearch)
            Color.clear.frame(height: 120).glassContentBackground(.settingsGroup)
        }
        .environment(\.glassBackdrop, source)
        let host = UIHostingController(rootView: content)
        for width: CGFloat in [375, 430] {
            host.view.frame = CGRect(x: 0, y: 0, width: width, height: 164)
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            XCTAssertTrue(source.surface === tab)
            XCTAssertFalse(tab.isRefreshing)
        }
    }
}

import SwiftUI
import UIKit
import XCTest
import WebKit
@testable import EnglishLearning

/// 方案 B 批次 B2（悬浮胶囊底栏与液态玻璃）行为与布局回归测试。
///
/// 覆盖范围：
/// 1. `GlassSurfacePolicy` 三条件无障碍门控（`enableBlur`、`reduceTransparency`、`tintAlpha < 0.95`）与三档渲染路由；
/// 2. 编译期/运行期液态玻璃双守卫与浅/深色着墨、选中胶囊/非选中态无障碍对比度参数；
/// 3. `Tokens.TabBar` 单一真值（62pt 胶囊、4pt 底距、69pt 内容避让和 500pt 最大宽）；
/// 4. 真实 `UIWindowScene` 中分别测量 Dock 占高与可见胶囊下移量，验证降级和辅助大字号下页脚不被遮挡。
final class GlassTabBarBehaviorTests: XCTestCase {
    // MARK: - 1. 三条件无障碍门控与三档材质路由

    func testGlassSurfacePolicyThreeConditionAccessibilityGate() {
        // 1) 开启系统“降低透明度”时拥有最高优先级：无论是否支持 iOS 26 液态玻璃或着墨多低，一律强制降级为不透明纯色。
        XCTAssertEqual(
            GlassSurfacePolicy.resolve(
                enableBlur: true,
                reduceTransparency: true,
                tintAlpha: GlassSurfacePolicy.lightGlassTintAlpha,
                supportsLiquidGlass: true
            ),
            .opaqueFallback
        )
        XCTAssertEqual(
            GlassSurfacePolicy.resolve(
                enableBlur: true,
                reduceTransparency: true,
                tintAlpha: GlassSurfacePolicy.darkGlassTintAlpha,
                supportsLiquidGlass: false
            ),
            .opaqueFallback
        )

        // 2) 业务显式关闭模糊时强制降级为不透明纯色。
        XCTAssertEqual(
            GlassSurfacePolicy.resolve(
                enableBlur: false,
                reduceTransparency: false,
                tintAlpha: 0.05,
                supportsLiquidGlass: true
            ),
            .opaqueFallback
        )

        // 3) 着墨不透明度达到或超过 0.95 阈值时强制降级，避免对几乎纯色的表面叠实时模糊。
        XCTAssertEqual(
            GlassSurfacePolicy.resolve(
                enableBlur: true,
                reduceTransparency: false,
                tintAlpha: 0.95,
                supportsLiquidGlass: true
            ),
            .opaqueFallback
        )
        XCTAssertEqual(
            GlassSurfacePolicy.resolve(
                enableBlur: true,
                reduceTransparency: false,
                tintAlpha: 1.0,
                supportsLiquidGlass: false
            ),
            .opaqueFallback
        )

        // 4) 三条件全部满足时：iOS 26+ 走原生液态玻璃，iOS 16–25 走 `.regularMaterial`。
        XCTAssertEqual(
            GlassSurfacePolicy.resolve(
                enableBlur: true,
                reduceTransparency: false,
                tintAlpha: 0.94,
                supportsLiquidGlass: true
            ),
            .nativeLiquidGlass
        )
        XCTAssertEqual(
            GlassSurfacePolicy.resolve(
                enableBlur: true,
                reduceTransparency: false,
                tintAlpha: GlassSurfacePolicy.lightGlassTintAlpha,
                supportsLiquidGlass: false
            ),
            .regularMaterial
        )
    }

    @MainActor
    func testFiveItemJumpFixtureKeepsOuterFrameWithAndWithoutMotion() async throws {
        // 这是外框基线，不从外框不动推断内部选中块一定没越界；后者要单独检查呈现帧。
        for still in [false, true] {
            func fixture(_ tab: AppTab) -> some View {
                CapsuleTabBar(selection: .constant(tab))
                    .frame(width: 360)
                    // 系统辅助功能环境值只读；用禁用动画的事务覆盖同一条无中间帧路径。
                    .transaction { if still { $0.disablesAnimations = true } }
                    .background(GlassLayoutProbe(identifier: "glass.jump"))
            }
            try await withHostedView(fixture(.home)) { window, host in
                let initial = try self.frame("glass.jump", in: window)
                for tab in AppTab.allCases + [.home, .me, .home, .home] {
                    host.rootView = AnyView(fixture(tab))
                    window.layoutIfNeeded()
                    XCTAssertEqual(try self.frame("glass.jump", in: window), initial)
                }
            }
        }
    }

    @MainActor
    func testSelectionPresentationFramesStayInsideInnerCapsule() throws {
        XCTAssertNil(AppMotionPolicy.resolvedAnimation(Tokens.Motion.tabSelection, reduceMotion: true))
        // 用显式插值帧覆盖中断、过冲、重选和反向。模拟器时钟跳帧也不会遗漏最危险的位置。
        for screen: CGFloat in [320, 375, 390, 430, 600] {
            for height: CGFloat in [54, 76] {
                let inner = CGRect(x: 4, y: 4, width: min(500, screen - 30) - 8, height: height)
                let item = inner.width / 5
                XCTAssertGreaterThanOrEqual(item, 44)
                for scale: CGFloat in [2, 3] {
                    for rtl in [false, true] {
                        // 按钮等宽，但两个标签的内容宽高不同，不能用整项宽度冒充着色尺寸。
                        let button = CGRect(x: inner.minX, y: inner.minY, width: item, height: height)
                        let content = CGRect(x: 0, y: 0, width: 25, height: height - 19)
                        var shape = TabSelectionShape(button: button, content: content)
                        XCTAssertEqual(shape.width, 41)
                        XCTAssertEqual(shape.height, height - 13)
                        XCTAssertEqual(shape.frame(in: inner).midX, button.midX, accuracy: 0.001)
                        for phase: CGFloat in [0, 0.2, 0.65, 0.4, 0.98, 1.08, 1, 1, 0.7, 0.1, -0.12, 0, 0] {
                            let t = rtl ? 1 - phase : phase
                            let x = inner.minX + item / 2 + t * (inner.width - item)
                            shape.animatableData = AnimatablePair(x, AnimatablePair(41 + 9 * t, height - 13 + 3 * t))
                            let frame = shape.frame(in: inner)
                            XCTAssertGreaterThanOrEqual(frame.minX, inner.minX - 0.0001)
                            XCTAssertLessThanOrEqual(frame.maxX, inner.maxX + 0.0001)
                            XCTAssertLessThan(frame.width, item)
                            XCTAssertEqual(frame.midY, inner.midY, accuracy: 0.001)
                            XCTAssertGreaterThanOrEqual(frame.minY - inner.minY, 5)
                            if t == 0 || t == 1 { XCTAssertEqual(frame.midX, x, accuracy: 1 / scale) }
                            try assertNoSelectedPixelsOutside(shape, inner: inner, scale: scale)
                        }
                        shape.height = 2 * inner.height
                        XCTAssertEqual(shape.frame(in: inner).height, height - 10)
                        shape.width = 2 * inner.width
                        XCTAssertEqual(shape.frame(in: inner).width, min(inner.width, item - Tokens.TabBar.innerPadding))
                    }
                }
            }
        }
    }

    /// 先像 SwiftUI 一样只裁选中块，再擦掉允许的范围（外扩恰好 1 个物理像素）。
    /// 用独立的圆角矩形作参照，剩余任意白色像素都代表有填充越界。
    @MainActor
    private func assertNoSelectedPixelsOutside(_ shape: TabSelectionShape, inner: CGRect, scale: CGFloat) throws {
        let w = Int((inner.maxX + 4) * scale), h = Int((inner.maxY + 4) * scale)
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.scaleBy(x: scale, y: scale)
        context.saveGState()
        context.addPath(Capsule().path(in: inner).cgPath)
        context.clip()
        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(shape.path(in: inner).cgPath)
        context.fillPath()
        context.restoreGState()
        let allowed = inner.insetBy(dx: -1 / scale, dy: -1 / scale)
        context.setShouldAntialias(false)
        context.setFillColor(gray: 0, alpha: 1)
        context.addPath(UIBezierPath(roundedRect: allowed, cornerRadius: allowed.height / 2).cgPath)
        context.fillPath()
        let bytes = UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: w * h)
        XCTAssertFalse(bytes.contains { $0 != 0 })
    }

    /// 在同一张纯底上合成实际兼容空栏，开关只影响光层。离屏绘制不保证包含系统 GPU
    /// 的全部材质效果，因此这里验证自绘层的最终像素，不把结果当作 OLED 或原生验收。
    @MainActor
    func testHorizontalBarCompositedRimOnBlackAndWhite() async throws {
        let size = CGSize(width: 360, height: 62)
        for scale: CGFloat in [2, 3] {
            for dark in [false, true] {
                let bar = GlassSurfaceView(frame: CGRect(origin: .zero, size: size))
                bar.configure(GlassSurfaceConfiguration(
                    canvas: (dark ? ThemePalette.darkOLED : .light).background, dark: dark,
                    scale: scale, increased: false, tintAlpha: dark ? 0.025 : 0.10,
                    sampling: false, displacement: false, highlights: true
                ), source: nil)
                bar.layoutIfNeeded()
                let rim = try XCTUnwrap(bar.subviews.flatMap { $0.subviews }.compactMap { $0 as? GlassRimView }.first)
                rim.layoutIfNeeded()
                // 等待一次后台绘制完成，不按固定毫秒数猜测 CI 主机速度。
                await rim.finishDrawing()
                XCTAssertNotNil(rim.layer.contents)
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = true
                format.preferredRange = .standard
                let canvas = UIGraphicsImageRenderer(size: size, format: format)
                func screenshot(_ enabled: Bool) throws -> GlassPixels {
                    rim.isHidden = !enabled
                    let image = canvas.image { context in
                        (dark ? UIColor.black : .white).setFill()
                        context.fill(bar.bounds)
                        bar.layer.render(in: context.cgContext)
                    }
                    return try GlassPixels(XCTUnwrap(image.cgImage))
                }
                let on = try screenshot(true), off = try screenshot(false)
                try checkContour(on: on, off: off, scale: scale, dark: dark)
                bar.disconnect()
            }
        }
        // 超过单边或面积上限时不分配大图；等于面积上限仍可由正常路径处理。
        XCTAssertNil(GlassOptics.rim(size: CGSize(width: 1400, height: 62), scale: 3, dark: true, increased: false))
        XCTAssertNil(GlassOptics.rim(size: CGSize(width: 600, height: 600), scale: 2, dark: false, increased: false))
    }

    private func checkContour(on: GlassPixels, off: GlassPixels, scale: CGFloat, dark: Bool) throws {
        // 独立于生产 sample() 构造 360×62pt 外轮廓。顺时针走一圈，左右端各取中间 30°，
        // 剩下四段圆弧和两段直边分开统计，避免长直边掩盖短弧上的缺口。
        var levels = [[Double]](repeating: [], count: 8)
        var gains = levels
        var missing: [Bool] = []
        func read(_ zone: Int, _ x: CGFloat, _ y: CGFloat, _ nx: CGFloat, _ ny: CGFloat) {
            var level = 0.0, gain = 0.0
            for step in 0...10 {
                let d = CGFloat(step) / 8
                let u = min(on.width - 1, max(0, Int((x - d * nx) * scale)))
                let v = min(on.height - 1, max(0, Int((y - d * ny) * scale)))
                let value = on.y(u, v), base = off.y(u, v)
                level = max(level, dark ? value : 255 - value)
                gain = max(gain, dark ? value - base : base - value)
            }
            levels[zone].append(level)
            gains[zone].append(gain)
            missing.append(gain < (dark ? 20 : 12))
        }
        for side in 0...1 {
            for i in 0..<298 {
                read(4 * side, side == 0 ? 31.5 + CGFloat(i) : 328.5 - CGFloat(i),
                     side == 0 ? 0 : 62, 0, side == 0 ? -1 : 1)
            }
            for i in 0..<98 {
                let angle = (CGFloat(side) - 0.5 + (CGFloat(i) + 0.5) / 98) * CGFloat.pi
                let nx = cos(angle), ny = sin(angle)
                let zone = 4 * side + (i < 41 ? 1 : (i < 57 ? 2 : 3))
                read(zone, (side == 0 ? 329 : 31) + 31 * nx, 31 + 31 * ny, nx, ny)
            }
        }
        var medians: [Double] = []
        for zone in levels.indices {
            let sorted = levels[zone].sorted(), n = sorted.count
            medians.append(sorted[n / 2])
            let label = "dark=\(dark) @\(scale)x zone=\(zone) n=\(n)"
            XCTAssertGreaterThanOrEqual(sorted[n / 2], dark ? 45 : 28, label)
            XCTAssertGreaterThanOrEqual(sorted[n / 10], dark ? 28 : 18, label)
            let covered = gains[zone].filter { $0 >= (dark ? 20 : 12) }.count
            XCTAssertGreaterThanOrEqual(covered * 100, 95 * n, label)
        }
        var gap = 0, longest = 0
        for lost in missing + missing.prefix(2) {
            gap = lost ? gap + 1 : 0
            longest = max(longest, gap)
        }
        XCTAssertLessThanOrEqual(longest, 2)
        // 左上迎光、右下背光；浅色检查暗线方向，深色检查主反光方向。
        XCTAssertGreaterThanOrEqual(dark ? medians[7] - medians[1] : medians[3] - medians[7], 12)
        var centerDelta = 0.0
        for y in 12..<50 {
            for x in 12..<348 where hypot(max(0, abs(Double(x) - 180) - 149), Double(y - 31)) <= 19 {
                let u = x * Int(scale), v = y * Int(scale)
                centerDelta = max(centerDelta, abs(on.y(u, v) - off.y(u, v)))
            }
        }
        XCTAssertLessThanOrEqual(centerDelta, 2)
    }

    @MainActor
    func testBackdropSourceRejectsSecureAndSpecialRenderingViews() throws {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 500, width: 390, height: 300))
        root.addSubview(scroll)
        XCTAssertEqual(GlassBackdropSource.scrollViews(in: root, intersecting: CGRect(x: 10, y: 600, width: 370, height: 65))?.count ?? 0, 1)

        let secure = UITextField(frame: CGRect(x: 20, y: 610, width: 120, height: 44))
        secure.isSecureTextEntry = true
        root.addSubview(secure)
        XCTAssertNil(GlassBackdropSource.scrollViews(in: root, intersecting: CGRect(x: 10, y: 600, width: 370, height: 65)))
        secure.removeFromSuperview()

        let web = WKWebView(frame: CGRect(x: 20, y: 610, width: 120, height: 44))
        root.addSubview(web)
        XCTAssertNil(GlassBackdropSource.scrollViews(in: root, intersecting: CGRect(x: 10, y: 600, width: 370, height: 65)))
    }

    func testSamplingGateKeepsDebugAblationAndReleaseKillSwitchIndependent() {
        #if DEBUG
        XCTAssertFalse(GlassExperiment.shouldSample(debugForce: false, releaseDefault: false, arguments: []))
        XCTAssertTrue(GlassExperiment.shouldSample(debugForce: true, releaseDefault: false, arguments: ["-G1Sample"]))
        XCTAssertFalse(GlassExperiment.shouldSample(debugForce: true, releaseDefault: true, arguments: ["-G1NoSampling"]))
        #else
        XCTAssertFalse(GlassExperiment.shouldSample(debugForce: false, releaseDefault: false, arguments: []))
        XCTAssertTrue(GlassExperiment.shouldSample(debugForce: true, releaseDefault: true, arguments: []))
        XCTAssertFalse(GlassExperiment.shouldSample(debugForce: true, releaseDefault: true, arguments: ["-G1NoSampling"]))
        #endif
    }

    func testGlassOpticsKeepsCenterNeutralAndMovesOnlyTheCurvedBand() {
        let size = CGSize(width: 62, height: 62)
        let center = GlassOptics.sample(CGPoint(x: 31, y: 31), in: size)
        XCTAssertEqual(center.offset.dx, 0, accuracy: 0.0001)
        XCTAssertEqual(center.offset.dy, 0, accuracy: 0.0001)

        let outer = GlassOptics.sample(CGPoint(x: 31, y: 0), in: size)
        let inner = GlassOptics.sample(CGPoint(x: 31, y: 10), in: size)
        let middle = GlassOptics.sample(CGPoint(x: 31, y: 4), in: size)
        XCTAssertEqual(outer.offset.dy, 0, accuracy: 0.0001)
        XCTAssertEqual(inner.offset.dy, 0, accuracy: 0.0001)
        XCTAssertGreaterThan(abs(middle.offset.dy), 3.0)
        XCTAssertLessThan(abs(middle.offset.dy), 3.5)

        // 相邻点的位移变化必须连续，避免滚动时边带出现跳变。
        let before = GlassOptics.sample(CGPoint(x: 31, y: 3.5), in: size).offset.dy
        let after = GlassOptics.sample(CGPoint(x: 31, y: 4.5), in: size).offset.dy
        XCTAssertLessThan(abs(after - before), 0.8)

        // 新峰值落在距边 4–6pt；水平栏横向特征与竖向特征都必须达到计划的 2pt 中位位移。
        for sampleSize in [CGSize(width: 360, height: 62), CGSize(width: 62, height: 360)] {
            var horizontal: [Double] = [], vertical: [Double] = []
            for edgeDistance in stride(from: CGFloat(4), through: CGFloat(6), by: CGFloat(0.25)) {
                let point = sampleSize.width > sampleSize.height
                    ? CGPoint(x: sampleSize.width / 2, y: edgeDistance)
                    : CGPoint(x: edgeDistance, y: sampleSize.height / 2)
                let offset = GlassOptics.sample(point, in: sampleSize).offset
                horizontal.append(abs(Double(offset.dx)))
                vertical.append(abs(Double(offset.dy)))
            }
            let movedAxis = sampleSize.width > sampleSize.height ? vertical : horizontal
            XCTAssertGreaterThanOrEqual(movedAxis.sorted()[movedAxis.count / 2], 2.0)
        }
        let centerOfBar = GlassOptics.sample(CGPoint(x: 180, y: 31), in: CGSize(width: 360, height: 62)).offset
        XCTAssertLessThanOrEqual(hypot(centerOfBar.dx, centerOfBar.dy), 0.5)
    }

    func testGlassOpticsRimUsesPhysicalScaleAndHasBlackBackgroundCoverage() throws {
        let image = try XCTUnwrap(GlassOptics.rim(
            size: CGSize(width: 62, height: 62), scale: 3, dark: true, increased: false
        ))
        XCTAssertEqual(image.width, 186)
        XCTAssertEqual(image.height, 186)
        XCTAssertEqual(image.alphaInfo, .premultipliedLast)
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        let stride = image.bytesPerRow
        func alpha(_ x: Int, _ y: Int) -> UInt8 {
            data[y * stride + x * 4 + 3]
        }
        // 白色预乘 alpha 覆盖纯黑时 R′=G′=B′=alpha；门槛 40 高于计划的 ΔY′≥24 下限。
        XCTAssertGreaterThanOrEqual(alpha(93, 0), 40) // 顶边
        XCTAssertGreaterThanOrEqual(alpha(93, 185), 40) // 底边
        XCTAssertGreaterThanOrEqual(alpha(0, 93), 40) // 左端
        XCTAssertGreaterThanOrEqual(alpha(185, 93), 40) // 右端
        // 采样点位于真实 45° 法线边带内侧；按半径减去圆心距确认，而非取圆外空像素。
        XCTAssertGreaterThan(alpha(27, 27), 24) // 左上圆弧
        XCTAssertGreaterThan(alpha(158, 27), 24) // 右上圆弧
        XCTAssertGreaterThan(alpha(27, 158), 24) // 左下圆弧
        XCTAssertGreaterThan(alpha(158, 158), 24) // 右下圆弧
        XCTAssertEqual(alpha(93, 93), 0) // 中心不应被整块泛灰
    }

    func testGlassFrameBudgetFallsFrom30To15ToDisabledOnRepeatedOverruns() {
        var budget = GlassFrameBudget()
        XCTAssertEqual(budget.frequency, 30)
        budget.record(main: 0.003, background: 0.009)
        budget.record(main: 0.003, background: 0.009)
        budget.record(main: 0.003, background: 0.009)
        XCTAssertEqual(budget.frequency, 15)
        budget.record(main: 0.003, background: 0.009)
        budget.record(main: 0.003, background: 0.009)
        budget.record(main: 0.003, background: 0.009)
        XCTAssertEqual(budget.frequency, 0)
        XCTAssertFalse(GlassFrameBudget.canSample(lowPower: true, thermal: .nominal))
        XCTAssertFalse(GlassFrameBudget.canSample(lowPower: false, thermal: .serious))
        XCTAssertTrue(GlassFrameBudget.canSample(lowPower: false, thermal: .fair))
    }

    func testSelectedTabForegroundKeepsContrastAcrossThemesAndRenderModes() {
        for palette in [ThemePalette.light, .darkOLED, .darkTinted] {
            let tint = palette == .light
                ? ThemeColorSpec(hex: 0x243B53, alpha: 0.10)
                : ThemeColorSpec(hex: 0xFFFFFF, alpha: 0.22)
            for mode in [GlassRenderMode.regularMaterial, .nativeLiquidGlass, .opaqueFallback] {
                for increased in [false, true] {
                    let fill = GlassSurfacePolicy.selectionFill(palette: palette, mode: mode, increasedContrast: increased)
                    if increased || mode == .opaqueFallback {
                        XCTAssertEqual(fill.alpha, 1, "降级时不应让滚动内容穿透选中底色")
                    } else {
                        XCTAssertEqual(fill, tint)
                    }
                    // 核对主题底上的合成效果，不把半透明着色本身当作不透明背景。
                    for base in [palette.card, palette.background] {
                        XCTAssertGreaterThanOrEqual(palette.textPrimary.contrastRatio(over: fill.composited(over: base)), 4.5)
                    }
                }
            }
        }
    }

    func testGlassSurfaceTintAndAccessibilityOpacityTokens() {
        // 对齐设计规范 2.3 节：浅色着墨 10%、深色着墨 2.5%，均远低于 0.95 降级阈值。
        XCTAssertEqual(GlassSurfacePolicy.defaultTintAlpha(for: .light), 0.10, accuracy: 0.0001)
        XCTAssertEqual(GlassSurfacePolicy.defaultTintAlpha(for: .dark), 0.025, accuracy: 0.0001)
        XCTAssertLessThan(GlassSurfacePolicy.defaultTintAlpha(for: .light), GlassSurfacePolicy.opaqueAlphaThreshold)
        XCTAssertLessThan(GlassSurfacePolicy.defaultTintAlpha(for: .dark), GlassSurfacePolicy.opaqueAlphaThreshold)

        // 非选中态前景不透明度：常规 0.65，开启降低透明度或增强对比度时抬高至 0.85 强化可读性。
        XCTAssertEqual(
            GlassSurfacePolicy.inactiveItemOpacity(reduceTransparency: false, increasedContrast: false),
            0.65,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            GlassSurfacePolicy.inactiveItemOpacity(reduceTransparency: true, increasedContrast: false),
            0.85,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            GlassSurfacePolicy.inactiveItemOpacity(reduceTransparency: false, increasedContrast: true),
            0.85,
            accuracy: 0.0001
        )
    }

    func testRuntimeLiquidGlassGuardMatchesCompilerAndOSAvailability() {
        let expected: Bool
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            expected = true
        } else {
            expected = false
        }
        #else
        expected = false
        #endif
        XCTAssertEqual(
            GlassSurfacePolicy.runtimeSupportsLiquidGlass,
            expected,
            "运行期液态玻璃守卫必须与编译期 Swift 6.2 及运行期 iOS 26 可用性严格一致"
        )
    }

    func testConfirmedSystemTabIconMappingsUseOutlineAndFillVariants() {
        let expected: [(AppTab, String, String)] = [
            (.home, "house", "house.fill"),
            (.study, "rectangle.stack", "rectangle.stack.fill"),
            (.chat, "bubble.left.and.bubble.right", "bubble.left.and.bubble.right.fill"),
            (.lessons, "book", "book.fill"),
            (.me, "person.crop.circle", "person.crop.circle.fill"),
        ]
        for (tab, outline, fill) in expected {
            XCTAssertEqual(tab.symbol(isSelected: false), outline)
            XCTAssertEqual(tab.symbol(isSelected: true), fill)
        }
    }

    @MainActor
    func testSharedSettingsRowMeasuresCompactIconAndKeepsLargeTypeReadable() async throws {
        for size in [DynamicTypeSize.large, .accessibility3] {
            let row = SpeakerGroupRow(title: "学习历史", subtitle: "较长的副标题仍然完整显示", symbol: "clock")
                .uiLayoutProbe("settingsList.row")
                .dynamicTypeSize(size)
            try await withHostedView(row) { window, _ in
                try await self.waitUntil(window, stage: "共享列表行和图标完成布局") {
                    self.optionalFrame("ui.measure.settingsList.icon", in: window) != nil &&
                        self.optionalFrame("ui.measure.settingsList.text", in: window) != nil
                }
                let rowFrame = try self.frame("ui.measure.settingsList.row", in: window)
                let iconFrame = try self.frame("ui.measure.settingsList.icon", in: window)
                XCTAssertEqual(iconFrame.size, CGSize(width: 29, height: 29))
                XCTAssertGreaterThanOrEqual(rowFrame.height, Tokens.CompactList.minimumRowHeight)
                XCTAssertTrue(rowFrame.insetBy(dx: -1, dy: -1).contains(iconFrame))
            }
        }
    }

    func testSettingsListTokensMatchCompactLayoutAndRemainTouchSafe() {
        XCTAssertEqual(Tokens.CompactList.pageGutter, 12)
        XCTAssertEqual(Tokens.CompactList.rowPadding, 12)
        XCTAssertEqual(Tokens.CompactList.minimumRowHeight, 52)
        XCTAssertEqual(Tokens.CompactList.iconSize, 29)
        XCTAssertEqual(Tokens.CompactList.iconSpacing, 8)
        XCTAssertEqual(Tokens.CompactList.groupSpacing, 12)
        XCTAssertEqual(Tokens.CompactList.headerSpacing, 8)
        XCTAssertEqual(Tokens.CompactList.cardRadius, 14)
        XCTAssertEqual(Tokens.CompactList.textInset, 49)
        XCTAssertGreaterThanOrEqual(Tokens.CompactList.minimumRowHeight, Tokens.TabBar.minimumTouchSize)
    }

    // MARK: - 2. Tokens.TabBar 与 EdgeEffect 单一真值守卫

    func testCapsuleDropProtectsHomeIndicatorAndStopsAtDesignLimit() {
        // 没有底部安全区或安全区很小时，不向屏幕外移动；空间充足时才逐步下移。
        XCTAssertEqual(Tokens.TabBar.capsuleDrop(safeBottom: 0), 0)
        XCTAssertEqual(Tokens.TabBar.capsuleDrop(safeBottom: 21), 0)
        XCTAssertEqual(Tokens.TabBar.capsuleDrop(safeBottom: 30), 8)
        // 34pt 安全区下比原先的 8pt 再低 4pt。宿主额外增大 inset 也不能继续下移。
        XCTAssertEqual(Tokens.TabBar.capsuleDrop(safeBottom: 34), 12)
        XCTAssertEqual(Tokens.TabBar.capsuleDrop(safeBottom: 300), 12)
    }

    func testTabBarGeometrySingleSourceOfTruthPreservesDockBudget() {
        XCTAssertEqual(Tokens.TabBar.iconSize, 21)
        XCTAssertEqual(Tokens.TabBar.itemSpacing, 2)
        XCTAssertEqual(Tokens.TabBar.minimumItemHeight, 54)
        XCTAssertEqual(Tokens.TabBar.innerPadding, 4)
        XCTAssertEqual(
            Tokens.TabBar.capsuleHeight,
            62,
            "悬浮胶囊本体必须精确对齐规范 2.3 节 62pt（54pt 项高 + 4pt×2 内距）"
        )
        XCTAssertEqual(Tokens.TabBar.topSpacing, 3)
        XCTAssertEqual(Tokens.TabBar.bottomSpacing, 4)
        XCTAssertEqual(
            Tokens.TabBar.totalDockHeight,
            69,
            "常规内容避让只包含 62pt 胶囊、3pt 顶距和 4pt 底距"
        )
        XCTAssertEqual(Tokens.TabBar.minimumTouchSize, 44)
        XCTAssertEqual(Tokens.TabBar.maxWidth, 500)

        // 自适应侧距：≤4 项 24pt，>4 项（如全站 5 Tab）15pt。
        XCTAssertEqual(Tokens.TabBar.horizontalMargin(itemCount: 3), 24)
        XCTAssertEqual(Tokens.TabBar.horizontalMargin(itemCount: 4), 24)
        XCTAssertEqual(Tokens.TabBar.horizontalMargin(itemCount: 5), 15)
        XCTAssertEqual(Tokens.TabBar.horizontalMargin(itemCount: AppTab.allCases.count), 15)

        XCTAssertEqual(Tokens.TabBar.selectionHorizontalPadding, 8)
        XCTAssertEqual(Tokens.TabBar.selectionVerticalPadding, 3)
    }

    /// 宽容器在胶囊左右各有 50pt 空白。读取两侧最外 8pt 的透明度，避开合法的轮廓阴影；
    /// 旧版铺满 Dock 的渐隐、分隔线和不透明底板都会在这些位置留下像素。
    @MainActor
    func testDockLeavesOuterMarginsTransparent() throws {
        // 渲染区域和像素缓冲区必须同高，否则检查透明边缘时可能漏掉底部几行像素。
        let height = Tokens.TabBar.totalDockHeight
        for scheme in [ColorScheme.light, .dark] {
            for blur in [true, false] {
                let dock = RootTabBarDock(selection: .constant(.home), enableBlur: blur)
                    .frame(width: 600, height: height)
                    .environment(\.colorScheme, scheme)
                let image = try XCTUnwrap(ImageRenderer(content: dock).cgImage)
                let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: Int(height), bitsPerComponent: 8,
                    bytesPerRow: 600, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 600, height: height))
                let alpha = UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: context.bytesPerRow * context.height)
                XCTAssertTrue(alpha.contains { $0 > 0 }, "防止空白渲染产生假通过")
                let outside = alpha.indices.filter { $0 % 600 < 8 || $0 % 600 >= 592 }
                XCTAssertFalse(outside.contains { alpha[$0] > 1 })
            }
        }
    }

    // MARK: - 3. 真实 UIWindowScene 悬浮底栏布局、降级与动态字体回归

    @MainActor
    func testRootTabBarDockMeasuresExactHeightAndAvoidsFooterOverlap() async throws {
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            GlassDockLayoutFixture(
                notificationCenter: notificationCenter,
                enableBlur: true,
                dynamicTypeSize: .large
            )
        ) { window, controller in
            // 宿主给底部至少留出 34pt。外框高度不随下移量变化，必须等胶囊也收到安全区后再测量。
            let expectedDrop: CGFloat = 12
            try await self.waitUntil(window, stage: "标准字号悬浮胶囊底栏与页脚收敛") {
                guard let dock = self.optionalFrame("glass.dock", in: window),
                      let capsule = self.optionalFrame("ui.measure.tab.capsule", in: window),
                      let footer = self.optionalFrame("glass.footer", in: window) else {
                    return false
                }
                let safeBottom = self.safeAreaMaxY(of: controller, in: window)
                return abs(dock.height - Tokens.TabBar.totalDockHeight) < 1 &&
                    abs(dock.maxY - safeBottom) < 1 &&
                    abs(capsule.maxY - safeBottom - expectedDrop) < 1 &&
                    abs(footer.maxY - dock.minY) < 1
            }

            let dock = try self.frame("glass.dock", in: window)
            let footer = try self.frame("glass.footer", in: window)
            let safeBottom = self.safeAreaMaxY(of: controller, in: window)

            XCTAssertEqual(
                dock.height,
                Tokens.TabBar.totalDockHeight,
                accuracy: 1,
                "BottomEdgeEffectBackdrop 必须留在 .background 内，不得额外撑大底栏占高"
            )
            XCTAssertEqual(dock.width, 393, accuracy: 1, "透明测量外壳仍占满屏宽")
            XCTAssertEqual(dock.maxY, safeBottom, accuracy: 1, "测量外壳底边仍锚定安全区上沿")
            let capsule = try self.frame("ui.measure.tab.capsule", in: window)
            XCTAssertEqual(capsule.maxY, safeBottom + expectedDrop, accuracy: 1, "底距缩小后，可见胶囊应比原位置低 4pt")
            // 宿主模拟至少 34pt 底部安全区。检查真实胶囊边界，而非仍贴着安全区上沿的透明外框。
            XCTAssertGreaterThanOrEqual(window.bounds.maxY - capsule.maxY, 22 - 1, "底部应保留 Home 指示条保护区和 4pt 留白")
            XCTAssertLessThanOrEqual(footer.maxY, capsule.minY, "可见胶囊不得遮挡页脚")
            XCTAssertEqual(capsule.height, 62, accuracy: 1)
            XCTAssertEqual(capsule.minX, 15, accuracy: 1)
            XCTAssertLessThanOrEqual(footer.maxY, dock.minY + 1, "页面底部栏必须完整避让悬浮底栏，不得重叠")

            // 验证标准 393pt 屏幕下，5 个 Tab 扣除左右各 15pt 侧距与左右各 4pt 内距后，
            // 每项可用宽度（约 71pt）与高度（大于 44pt）均远超 Apple HIG 44×44pt 最小触控目标。
            let horizontalMargin = Tokens.TabBar.horizontalMargin(itemCount: AppTab.allCases.count)
            let itemWidth = (dock.width - horizontalMargin * 2 - Tokens.TabBar.innerPadding * 2) / CGFloat(AppTab.allCases.count)
            XCTAssertGreaterThanOrEqual(itemWidth, Tokens.TabBar.minimumTouchSize)
            XCTAssertGreaterThanOrEqual(Tokens.TabBar.minimumItemHeight, Tokens.TabBar.minimumTouchSize)
        }
    }

    @MainActor
    func testCapsuleTabBarMeasuresExact62ptHeightAndClampsMaxWidthTo500pt() async throws {
        // 在宽 600pt 容器内直接测量 CapsuleTabBar，验证本体高度精确为 62pt，且外框宽度被 maxWidth(500) 钳制。
        try await withHostedView(
            CapsuleGeometryFixture(),
            windowSize: CGSize(width: 600, height: 400)
        ) { window, _ in
            try await self.waitUntil(window, stage: "胶囊本体 62pt 高度与 500pt 最大宽度上限收敛") {
                guard let capsule = self.optionalFrame("glass.capsule", in: window) else { return false }
                return abs(capsule.height - Tokens.TabBar.capsuleHeight) < 1 &&
                    abs(capsule.width - Tokens.TabBar.maxWidth) < 1
            }

            let capsule = try self.frame("glass.capsule", in: window)
            XCTAssertEqual(capsule.height, Tokens.TabBar.capsuleHeight, accuracy: 1, "胶囊本体高度必须严格等于 62pt")
            XCTAssertEqual(capsule.width, Tokens.TabBar.maxWidth, accuracy: 1, "宽容器下胶囊宽度必须封顶在 500pt")
        }
    }

    @MainActor
    func testOpaqueFallbackDockPreservesExactGeometryWithoutLayoutJump() async throws {
        // enableBlur = false 与 accessibilityReduceTransparency = true 共同走 GlassRenderMode.opaqueFallback 分支。
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            GlassDockLayoutFixture(
                notificationCenter: notificationCenter,
                enableBlur: false,
                dynamicTypeSize: .large
            )
        ) { window, controller in
            try await self.waitUntil(window, stage: "不透明降级态悬浮底栏与页脚收敛") {
                guard let dock = self.optionalFrame("glass.dock", in: window),
                      let footer = self.optionalFrame("glass.footer", in: window) else {
                    return false
                }
                let safeBottom = self.safeAreaMaxY(of: controller, in: window)
                return abs(dock.height - Tokens.TabBar.totalDockHeight) < 1 &&
                    abs(dock.maxY - safeBottom) < 1 &&
                    abs(footer.maxY - dock.minY) < 1
            }

            let dock = try self.frame("glass.dock", in: window)
            let footer = try self.frame("glass.footer", in: window)
            XCTAssertEqual(dock.height, Tokens.TabBar.totalDockHeight, accuracy: 1, "降级态底栏占高必须与材质态完全一致")
            XCTAssertLessThanOrEqual(footer.maxY, dock.minY + 1, "降级态下页面页脚同样不得被底栏遮挡")
        }
    }

    @MainActor
    func testAccessibilityDynamicTypeExpandsCapsuleAndKeepsFooterClear() async throws {
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            GlassDockLayoutFixture(
                notificationCenter: notificationCenter,
                enableBlur: true,
                dynamicTypeSize: .accessibility3
            )
        ) { window, controller in
            try await self.waitUntil(window, stage: "辅助大字号下悬浮底栏撑高并保持页脚避让") {
                guard let dock = self.optionalFrame("glass.dock", in: window),
                      let footer = self.optionalFrame("glass.footer", in: window) else {
                    return false
                }
                let safeBottom = self.safeAreaMaxY(of: controller, in: window)
                return dock.height >= Tokens.TabBar.totalDockHeight - 1 &&
                    abs(dock.maxY - safeBottom) < 1 &&
                    footer.maxY <= dock.minY + 1
            }

            let dock = try self.frame("glass.dock", in: window)
            let footer = try self.frame("glass.footer", in: window)
            XCTAssertGreaterThanOrEqual(dock.height, Tokens.TabBar.totalDockHeight - 1)
            XCTAssertLessThanOrEqual(footer.maxY, dock.minY + 1, "大字号撑高底栏后，安全区 inset 必须同步抬高页脚")
        }
    }

    // MARK: - 辅助断言与真实窗口生命周期托管

    @MainActor
    private func withHostedView<Content: View>(
        _ rootView: Content,
        windowSize: CGSize = CGSize(width: 393, height: 852),
        body: @MainActor (UIWindow, UIHostingController<AnyView>) async throws -> Void
    ) async throws {
        let controller = UIHostingController(rootView: AnyView(rootView))
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "测试宿主缺少可用的 UIWindowScene"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: windowSize)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.additionalSafeAreaInsets.top = max(0, 59 - window.safeAreaInsets.top)
        controller.additionalSafeAreaInsets.bottom = max(0, 34 - window.safeAreaInsets.bottom)
        window.layoutIfNeeded()

        do {
            try await body(window, controller)
        } catch {
            await tearDownHost(window, controller: controller)
            throw error
        }
        await tearDownHost(window, controller: controller)
    }

    @MainActor
    private func tearDownHost(_ window: UIWindow, controller: UIHostingController<AnyView>) async {
        controller.rootView = AnyView(EmptyView())
        window.layoutIfNeeded()
        await Task.yield()
        try? await Task.sleep(nanoseconds: 20_000_000)
        window.isHidden = true
        await Task.yield()
        try? await Task.sleep(nanoseconds: 20_000_000)
        window.rootViewController = nil
        window.windowScene = nil
        await Task.yield()
        try? await Task.sleep(nanoseconds: 20_000_000)
    }

    @MainActor
    private func safeAreaMaxY(of controller: UIViewController, in window: UIWindow) -> CGFloat {
        controller.view.convert(controller.view.safeAreaLayoutGuide.layoutFrame, to: window).maxY
    }

    @MainActor
    private func frame(_ identifier: String, in window: UIWindow) throws -> CGRect {
        let view = try XCTUnwrap(find(identifier, in: window), "未找到测量视图：\(identifier)")
        return view.convert(view.bounds, to: window)
    }

    @MainActor
    private func optionalFrame(_ identifier: String, in window: UIWindow) -> CGRect? {
        guard let view = find(identifier, in: window) else { return nil }
        return view.convert(view.bounds, to: window)
    }

    @MainActor
    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let match = find(identifier, in: child) { return match }
        }
        return nil
    }

    @MainActor
    private func waitUntil(
        _ window: UIWindow,
        stage: String,
        timeout: TimeInterval = 5.0,
        matches: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var attempts = 0
        while attempts < 3 || Date() < deadline {
            attempts += 1
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let safeBottom = window.rootViewController.map { safeAreaMaxY(of: $0, in: window) }
        // 超时失败前输出当前窗口、安全区、底栏与页脚的实际坐标，便于 CI 日志快速定位布局偏差，不改变任何断言条件。
        print(
            "悬浮底栏布局诊断 stage=\(stage) attempts=\(attempts) window=\(window.bounds) " +
            "safeBottom=\(String(describing: safeBottom)) dock=\(String(describing: optionalFrame("glass.dock", in: window))) " +
            "footer=\(String(describing: optionalFrame("glass.footer", in: window))) " +
            "capsule=\(String(describing: optionalFrame("glass.capsule", in: window)))"
        )
        XCTFail("悬浮底栏布局测试未在时限内收敛（阶段：\(stage)）")
        throw CancellationError()
    }
}

/// 独立布局夹具：在不连接登录与网络的前提下，真实挂载 `RootTabLayout` + `NavigationStack` + `RootTabBarDock`。
private struct GlassDockLayoutFixture: View {
    let notificationCenter: NotificationCenter
    let enableBlur: Bool
    let dynamicTypeSize: DynamicTypeSize
    @State private var selection: AppTab = .home

    var body: some View {
        RootTabLayout(notificationCenter: notificationCenter) {
            NavigationStack {
                VStack(spacing: 0) {
                    ScrollView {
                        Color.clear.frame(height: 1_200)
                    }
                    GlassLayoutProbe(identifier: "glass.footer")
                        .frame(height: 56)
                }
                .navigationTitle("液态玻璃底栏测试")
                .navigationBarTitleDisplayMode(.inline)
            }
            .appBottomScrollEdgeEffect(for: .bottom)
        } bar: {
            RootTabBarDock(selection: $selection, enableBlur: enableBlur)
                .background(GlassLayoutProbe(identifier: "glass.dock"))
        }
        .environment(\.dynamicTypeSize, dynamicTypeSize)
    }
}

/// 宽容器几何夹具：独立测量 `CapsuleTabBar` 本体高度（62pt）与 `Tokens.TabBar.maxWidth`（500pt）上限。
private struct CapsuleGeometryFixture: View {
    @State private var selection: AppTab = .home

    var body: some View {
        VStack {
            Spacer()
            CapsuleTabBar(selection: $selection)
                .frame(maxWidth: Tokens.TabBar.maxWidth)
                .background(GlassLayoutProbe(identifier: "glass.capsule"))
                .padding(.horizontal, Tokens.TabBar.horizontalMargin(itemCount: AppTab.allCases.count))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 透明 UIKit 坐标测量探针，仅读取最终渲染后的窗口坐标，不干预业务视图交互或布局。
private struct GlassLayoutProbe: UIViewRepresentable {
    let identifier: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = identifier
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// 所有截图先转成 sRGB 8 位再算 Y′，不能直接把设备 BGRA 的第一个字节当成亮度。
private struct GlassPixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    init(_ image: CGImage) throws {
        let w = image.width, h = image.height
        width = w
        height = h
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        bytes = pixels
    }

    func y(_ x: Int, _ y: Int) -> Double {
        let i = 4 * (y * width + x)
        return 0.2126 * Double(bytes[i]) + 0.7152 * Double(bytes[i + 1]) + 0.0722 * Double(bytes[i + 2])
    }
}

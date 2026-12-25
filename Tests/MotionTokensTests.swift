import SwiftUI
import XCTest
@testable import EnglishLearning

/// 方案 B 动效契约与无障碍降级策略单元测试：
/// 直接断言弹簧纯值规格（含 `tabSelection` 重签）、iOS 16 `(duration, bounce)` 换算、
/// 非弹簧时序曲线梯度、波形数学公式以及 `reduceMotion` / `reduceTransparency` 降级判据。
final class MotionTokensTests: XCTestCase {
    func testTabSelectionContractResignedToSchemeBSpring() {
        // 核验方案 B（C5 & 6.2）重签后的底栏胶囊弹簧精确数值：response 0.32, dampingFraction 0.82。
        XCTAssertEqual(Tokens.Motion.tabSelectionSpec.response, 0.32, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.tabSelectionSpec.dampingFraction, 0.82, accuracy: 0.0001)
        XCTAssertFalse(Tokens.Motion.tabSelectionSpec.isInteractive)
    }

    func testSchemeBSpringSpecsMatchDesignSpecification() {
        // 1. 临界阻尼零过冲 snappy(0.28, 1.0)
        XCTAssertEqual(Tokens.Motion.snappySpec, Tokens.Motion.SpringSpec(response: 0.28, dampingFraction: 1.0))

        // 2. 手势松手续滑 interactive(0.30, 0.85, interactiveSpring)
        XCTAssertEqual(
            Tokens.Motion.interactiveSpec,
            Tokens.Motion.SpringSpec(response: 0.30, dampingFraction: 0.85, isInteractive: true)
        )

        // 3. 80ms 极快跟手 tracking(0.08, 0.85, interactiveSpring)
        XCTAssertEqual(
            Tokens.Motion.trackingSpec,
            Tokens.Motion.SpringSpec(response: 0.08, dampingFraction: 0.85, isInteractive: true)
        )

        // 4. 既有稳重通用弹簧 standard(0.35, 0.85)
        XCTAssertEqual(Tokens.Motion.standardSpec, Tokens.Motion.SpringSpec(response: 0.35, dampingFraction: 0.85))

        // 5. 大卡片展开回位 cardExpand(0.40, 0.88) ← 等价于 (duration: 0.40, bounce: 0.12)
        XCTAssertEqual(Tokens.Motion.cardExpandSpec.response, 0.40, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.cardExpandSpec.dampingFraction, 0.88, accuracy: 0.0001)

        // 6. 高刚度大阻尼形变 contextMorph(0.38, 0.86)
        XCTAssertEqual(Tokens.Motion.contextMorphSpec.response, 0.38, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.contextMorphSpec.dampingFraction, 0.86, accuracy: 0.0001)
    }

    func testIOS16DurationBounceConversionRules() {
        let critical = Tokens.Motion.SpringSpec.fromDurationBounce(duration: 0.30, bounce: 0.0)
        XCTAssertEqual(critical.response, 0.30, accuracy: 0.0001)
        XCTAssertEqual(critical.dampingFraction, 1.0, accuracy: 0.0001)

        let card = Tokens.Motion.SpringSpec.fromDurationBounce(duration: 0.40, bounce: 0.12)
        XCTAssertEqual(card.response, 0.40, accuracy: 0.0001)
        XCTAssertEqual(card.dampingFraction, 0.88, accuracy: 0.0001)

        // 异常越界 bounce 自动钳制在 [0, 1]
        let clampedLow = Tokens.Motion.SpringSpec.fromDurationBounce(duration: 0.25, bounce: -0.5)
        XCTAssertEqual(clampedLow.dampingFraction, 1.0, accuracy: 0.0001)
        let clampedHigh = Tokens.Motion.SpringSpec.fromDurationBounce(duration: 0.25, bounce: 1.5)
        XCTAssertEqual(clampedHigh.dampingFraction, 0.0, accuracy: 0.0001)
    }

    func testNonSpringTimingCurvesAndDurationsMatchSpecification() {
        // 标准 .slide 三次贝塞尔曲线 (0.33, 0.52, 0.25, 0.99), 0.30s
        XCTAssertEqual(
            Tokens.Motion.slideSpec,
            Tokens.Motion.TimingCurveSpec(c0x: 0.33, c0y: 0.52, c1x: 0.25, c1y: 0.99, duration: 0.30)
        )

        // 极速显隐梯度与微反馈时长
        XCTAssertEqual(Tokens.Motion.fastFadeDuration, 0.05, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.portalSwapDuration, 0.10, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.undoDigitDuration, 0.12, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.highlightInDuration, 0.16, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.highlightOutDuration, 0.20, accuracy: 0.0001)

        // Tab 图标微压回弹实测参数（0.10s + 0.14s = 0.24s, 缩放 0.87）
        XCTAssertEqual(Tokens.Motion.tabIconPressDownDuration, 0.10, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.tabIconPressUpDuration, 0.14, accuracy: 0.0001)
        XCTAssertEqual(
            Tokens.Motion.tabIconPressDownDuration + Tokens.Motion.tabIconPressUpDuration,
            0.24,
            accuracy: 0.0001
        )
        XCTAssertEqual(Tokens.Motion.tabIconPressedScale, 0.87, accuracy: 0.0001)

        // 保留既有 2.0s 呼吸光晕与 0.25s / 0.30s 兼容基数
        XCTAssertEqual(Tokens.Motion.recordingPulseDuration, 2.0, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.pageTransitionDuration, 0.25, accuracy: 0.0001)
        XCTAssertEqual(Tokens.Motion.flashcardDuration, 0.30, accuracy: 0.0001)
    }

    func testAccessibilityReduceMotionAndTransparencyDegradationPolicies() {
        // 动画解析：减弱动态效果时必须返回 nil，正常态保留原动画
        XCTAssertNil(AppMotionPolicy.resolvedAnimation(Tokens.Motion.snappy, reduceMotion: true))
        XCTAssertNotNil(AppMotionPolicy.resolvedAnimation(Tokens.Motion.snappy, reduceMotion: false))

        // 按压微缩放：减弱动态效果时恒为 1.0
        XCTAssertEqual(AppMotionPolicy.pressScale(isPressed: true, reduceMotion: false), 0.97, accuracy: 0.0001)
        XCTAssertEqual(AppMotionPolicy.pressScale(isPressed: false, reduceMotion: false), 1.0, accuracy: 0.0001)
        XCTAssertEqual(AppMotionPolicy.pressScale(isPressed: true, reduceMotion: true), 1.0, accuracy: 0.0001)

        // 3D 翻面角度：减弱动态效果时恒为 0°
        XCTAssertEqual(AppMotionPolicy.flipAngle(targetAngle: 180, reduceMotion: false), 180, accuracy: 0.0001)
        XCTAssertEqual(AppMotionPolicy.flipAngle(targetAngle: 180, reduceMotion: true), 0, accuracy: 0.0001)

        // 2.0s 呼吸光晕暂停判据：reduceMotion 或非前台任一成立即暂停
        XCTAssertFalse(AppMotionPolicy.shouldPausePulse(reduceMotion: false, isSceneActive: true))
        XCTAssertTrue(AppMotionPolicy.shouldPausePulse(reduceMotion: true, isSceneActive: true))
        XCTAssertTrue(AppMotionPolicy.shouldPausePulse(reduceMotion: false, isSceneActive: false))

        // 条件毛玻璃门控：reduceTransparency 开启时必须退回不透明纯色表面
        XCTAssertTrue(AppMotionPolicy.usesFloatingMaterial(reduceTransparency: false))
        XCTAssertFalse(AppMotionPolicy.usesFloatingMaterial(reduceTransparency: true))

        // 数字滚变过渡降级
        XCTAssertTrue(AppMotionPolicy.usesNumericTextTransition(reduceMotion: false))
        XCTAssertFalse(AppMotionPolicy.usesNumericTextTransition(reduceMotion: true))
    }

    func testWaveformMathEMASmoothingAdaptiveBarCountAndReduceMotionHeight() {
        // 核验 EMA 公式：prev * 0.35 + raw * 0.65
        let step1 = AppVoiceWaveformMath.emaSmooth(previous: 0, raw: 1.0)
        XCTAssertEqual(step1, 0.65, accuracy: 0.0001)
        let step2 = AppVoiceWaveformMath.emaSmooth(previous: step1, raw: 0.0)
        XCTAssertEqual(step2, 0.65 * 0.35, accuracy: 0.0001)
        // 非有限输入安全归零
        XCTAssertEqual(AppVoiceWaveformMath.emaSmooth(previous: .nan, raw: .infinity), 0, accuracy: 0.0001)

        // 柱数严格自适应在 24...36 之间
        XCTAssertEqual(AppVoiceWaveformMath.barCount(forWidth: 60), 24)
        XCTAssertEqual(AppVoiceWaveformMath.barCount(forWidth: 180), 30)
        XCTAssertEqual(AppVoiceWaveformMath.barCount(forWidth: 400), 36)

        // 静音基底最小高 4pt；reduceMotion 降级为平缓低振幅阶梯
        XCTAssertEqual(AppVoiceWaveformMath.barHeight(level: 0, maxHeight: 40, reduceMotion: false), 4, accuracy: 0.0001)
        XCTAssertEqual(AppVoiceWaveformMath.barHeight(level: 1, maxHeight: 40, reduceMotion: false), 40, accuracy: 0.0001)
        let reducedPeak = AppVoiceWaveformMath.barHeight(level: 1, maxHeight: 40, reduceMotion: true)
        XCTAssertLessThan(reducedPeak, 25, "减弱动态效果时波形柱高应限制为低振幅静态阶梯")
    }
}

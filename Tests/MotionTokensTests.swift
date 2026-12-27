import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 方案 B 动效契约与无障碍降级策略单元测试：
/// 直接断言七个角色的弹簧规格、iOS 16 `(duration, bounce)` 换算、
/// 非弹簧时序曲线梯度、波形数学公式以及 `reduceMotion` / `reduceTransparency` 降级判据。
final class MotionTokensTests: XCTestCase {
    func testSchemeBSpringSpecsMatchDesignSpecification() {
        // 预期值直接写设计常量，不用生产代码的构造器默认值。这样即使默认的融合时长或交互开关
        // 被误改，测试也不会跟着一起变。末列只有跟手和松手回位两个角色为 true。
        let roles: [(String, Tokens.Motion.SpringSpec, Double, Double, Bool)] = [
            ("snappy", Tokens.Motion.snappySpec, 0.28, 1.00, false),
            ("standard", Tokens.Motion.standardSpec, 0.35, 0.85, false),
            ("tracking", Tokens.Motion.trackingSpec, 0.08, 0.85, true),
            ("interactive", Tokens.Motion.interactiveSpec, 0.30, 0.85, true),
            ("tabSelection", Tokens.Motion.tabSelectionSpec, 0.40, 0.88, false),
            ("cardExpand", Tokens.Motion.cardExpandSpec, 0.40, 0.88, false),
            ("contextMorph", Tokens.Motion.contextMorphSpec, 0.38, 0.86, false)
        ]
        for (name, spec, response, damping, interactive) in roles {
            XCTAssertEqual(spec.response, response, name)
            XCTAssertEqual(spec.dampingFraction, damping, name)
            XCTAssertEqual(spec.blendDuration, 0, name)
            XCTAssertEqual(spec.isInteractive, interactive, name)
        }
    }

    func testSharedSpringAndLegacyStandardParametersStayInSync() {
        // 上面逐项锁定手感，这里单独检查角色之间的约定，避免两个入口一起改错却仍然相等。
        XCTAssertEqual(Tokens.Motion.tabSelectionSpec, Tokens.Motion.cardExpandSpec)
        XCTAssertEqual(Tokens.Motion.springResponse, 0.35)
        XCTAssertEqual(Tokens.Motion.springDampingFraction, 0.85)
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

    @MainActor
    func testReduceMotionUpdatesStateWithoutAllowingImplicitAnimations() async throws {
        // 仅检查 resolvedAnimation 返回 nil 还不够：子视图可能再给这次更新加上隐式动画。
        // 在真实 SwiftUI 视图里观察这一次状态变化，确认事务既没有弹簧，也禁止再添加动画。
        let ready = expectation(description: "视图已挂载，可以更新状态")
        let updated = expectation(description: "视图收到目标状态的事务")
        var presented: Binding<Bool>?
        var observed: Transaction?
        let probe = MotionTransactionProbe { binding in
            presented = binding
            ready.fulfill()
        } onUpdate: { transaction in
            // SwiftUI 可能多次计算视图，只记录首次到达目标状态的事务。
            guard observed == nil else { return }
            observed = transaction
            updated.fulfill()
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: probe)
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }

        // 先等首次挂载完成，再触发更新，避免把初次布局时没有动画误当作降级成功。
        await fulfillment(of: [ready], timeout: 2)
        let binding = try XCTUnwrap(presented)
        withAppAnimation(Tokens.Motion.cardExpand, reduceMotion: true) {
            binding.wrappedValue = true
        }
        await fulfillment(of: [updated], timeout: 2)
        let transaction = try XCTUnwrap(observed)
        XCTAssertNil(transaction.animation)
        XCTAssertTrue(transaction.disablesAnimations)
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

/// 测试专用：让 SwiftUI 管理真实的 @State，挂载后才把可写的绑定交给测试。
/// 捕获本次渲染的值，忽略初始的 false，只读取事务，不在探针里修改动画策略。
private struct MotionTransactionProbe: View {
    @State private var isPresented = false
    let onReady: (Binding<Bool>) -> Void
    let onUpdate: (Transaction) -> Void

    var body: some View {
        Color.clear
            .frame(height: isPresented ? 2 : 1)
            .transaction { [isPresented] transaction in
                if isPresented { onUpdate(transaction) }
            }
            .onAppear { onReady($isPresented) }
    }
}

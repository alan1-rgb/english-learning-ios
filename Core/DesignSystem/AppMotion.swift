import SwiftUI

/// 方案 B 动效基座：
/// 1. 用纯值结构体 `SpringSpec` / `TimingCurveSpec` 保存所有弹簧与曲线参数，
///    既能在 iOS 16.0+ 上用公开 API 构造 SwiftUI `Animation`，又能让单元测试直接精确断言数值；
/// 2. 提供 `withAppAnimation`、`appAnimation` 与 `AppMotionPolicy`，把 `accessibilityReduceMotion`
///    的降级逻辑集中收口，避免业务页面忘记判断而残留裸 `withAnimation`。

extension Tokens.Motion {
    /// 弹簧参数纯值规格（兼容 iOS 16.0+ 公开 `Animation.spring` / `Animation.interactiveSpring` API）。
    ///
    /// 为什么不直接把 `SwiftUI.Animation` 拿去做单元测试？
    /// 因为 `Animation` 是不透明类型，无法在测试中读取内部的 `response` 与 `dampingFraction`；
    /// 拆出纯值结构体后，运行时直接由它生成 `Animation`，测试则直接校验数值真值，保证“测即所用”。
    struct SpringSpec: Equatable, Hashable, Sendable {
        /// 弹簧响应时间（秒）：数值越小，动作越干脆迅速。
        let response: Double
        /// 阻尼系数（`0.0...1.0`）：`1.0` 为临界阻尼无回弹，`0.82~0.88` 为轻微柔和收尾。
        let dampingFraction: Double
        /// 动画打断融合时长（秒），默认 `0` 让连续点击/重抓即时顺滑衔接。
        let blendDuration: Double
        /// 是否使用手势跟手型 `.interactiveSpring`（适合拖拽追踪与松手续滑，自动继承手势初速度）。
        let isInteractive: Bool

        init(
            response: Double,
            dampingFraction: Double,
            blendDuration: Double = 0,
            isInteractive: Bool = false
        ) {
            self.response = response
            self.dampingFraction = dampingFraction
            self.blendDuration = blendDuration
            self.isInteractive = isInteractive
        }

        /// 按方案 B 规范第 3.1 节换算公式，把 iOS 17 的 `(duration, bounce)` 精确等价为 iOS 16 的 `(response, dampingFraction)`：
        /// - `response = duration`
        /// - `bounce <= 0` 时取 `1.0`（临界阻尼），否则取 `max(0, 1.0 - bounce)`。
        static func fromDurationBounce(
            duration: Double,
            bounce: Double,
            blendDuration: Double = 0,
            isInteractive: Bool = false
        ) -> SpringSpec {
            let clampedBounce = min(max(bounce, 0.0), 1.0)
            let damping = clampedBounce == 0 ? 1.0 : max(0.0, 1.0 - clampedBounce)
            return SpringSpec(
                response: duration,
                dampingFraction: damping,
                blendDuration: blendDuration,
                isInteractive: isInteractive
            )
        }

        /// 生成 iOS 16.0+ 原生公开 SwiftUI 弹簧动画对象。
        var animation: Animation {
            if isInteractive {
                return .interactiveSpring(
                    response: response,
                    dampingFraction: dampingFraction,
                    blendDuration: blendDuration
                )
            }
            return .spring(
                response: response,
                dampingFraction: dampingFraction,
                blendDuration: blendDuration
            )
        }
    }

    /// 三次贝塞尔时序曲线纯值规格，用于描述标准 `.slide` 等非弹簧过渡曲线。
    struct TimingCurveSpec: Equatable, Hashable, Sendable {
        let c0x: Double
        let c0y: Double
        let c1x: Double
        let c1y: Double
        let duration: Double

        /// 生成 SwiftUI `Animation.timingCurve`。
        var animation: Animation {
            .timingCurve(c0x, c0y, c1x, c1y, duration: duration)
        }
    }
}

/// 统一的无障碍动态效果降级策略纯函数集：
/// 集中管理 `accessibilityReduceMotion` 与 `accessibilityReduceTransparency` 开启时的降级决策，
/// 方便在各个视图组件与单元测试中复用同一套判据。
enum AppMotionPolicy {
    /// 统一按钮按压时的默认微缩放比例（按下轻缩至 97%，减弱动态效果时恒为 1.0）。
    static let defaultButtonPressedScale: CGFloat = 0.97

    /// 根据是否开启「减弱动态效果」返回生效动画；开启时返回 `nil` 表示立即切态。
    static func resolvedAnimation(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// 计算按钮按压时的视觉缩放比例：开启「减弱动态效果」时恒为 `1.0`，改由颜色/描边表达按压态。
    static func pressScale(
        isPressed: Bool,
        reduceMotion: Bool,
        pressedScale: CGFloat = defaultButtonPressedScale
    ) -> CGFloat {
        guard isPressed, !reduceMotion else { return 1.0 }
        return pressedScale
    }

    /// 计算 3D 翻面角度：开启「减弱动态效果」时恒为 `0°`，防止透视翻转引发眩晕。
    static func flipAngle(targetAngle: Double, reduceMotion: Bool) -> Double {
        reduceMotion ? 0.0 : targetAngle
    }

    /// 计算呼吸脉冲光晕是否应该暂停：当开启「减弱动态效果」或 App 不在前台时均必须暂停。
    static func shouldPausePulse(reduceMotion: Bool, isSceneActive: Bool) -> Bool {
        reduceMotion || !isSceneActive
    }

    /// 计算悬浮 Toast 是否使用系统半透明毛玻璃：
    /// 严格遵守方案 B 第 2.3 节门控——当系统开启「降低透明度」时必须关闭模糊，退回不透明高对比纯色底。
    static func usesFloatingMaterial(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }

    /// 计算是否启用数字平滑滚变过渡（`.contentTransition(.numericText())`）：
    /// 开启「减弱动态效果」时关闭数字滚动过渡，直接静态更新文本。
    static func usesNumericTextTransition(reduceMotion: Bool) -> Bool {
        !reduceMotion
    }
}

/// 全站统一的显式动画触发入口，替代裸写 `withAnimation(...)`：
/// - 正常态：使用传入的方案 B 动画令牌执行状态更新；
/// - 减弱动态效果（`reduceMotion == true`）：禁用动画直接执行闭包，确保全站无漏网动画。
@discardableResult
func withAppAnimation<Result>(
    _ animation: Animation? = Tokens.Motion.standard,
    reduceMotion: Bool,
    _ body: () throws -> Result
) rethrows -> Result {
    if reduceMotion {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        return try withTransaction(transaction, body)
    }
    return try withAnimation(animation, body)
}

extension View {
    /// 全站统一的值驱动动画修饰符：自动感知 `reduceMotion`，并在开启减弱动态效果时传 `nil` 立即切态。
    /// 遵守防抖纪律：请只把 `value` 绑定到稳定业务状态值，不要绑定到派生的浮点 `CGRect`。
    func appAnimation<V: Equatable>(
        _ animation: Animation?,
        value: V,
        reduceMotion: Bool
    ) -> some View {
        self.animation(AppMotionPolicy.resolvedAnimation(animation, reduceMotion: reduceMotion), value: value)
    }

    /// 条件启用 iOS 16.0+ 原生数字平滑过渡（`.numericText()`）：
    /// 正常态让时长、学习进度和倒计时数字平滑滚动；开启「减弱动态效果」时退回 `.identity` 静态切换。
    @ViewBuilder
    func appNumericTextTransition(reduceMotion: Bool) -> some View {
        if AppMotionPolicy.usesNumericTextTransition(reduceMotion: reduceMotion) {
            self.contentTransition(.numericText())
        } else {
            self.contentTransition(.identity)
        }
    }
}

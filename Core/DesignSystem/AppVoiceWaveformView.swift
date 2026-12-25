import SwiftUI

/// 音频波形纯数学计算辅助：抽离为无视图依赖的纯函数，供 `ChatVoiceInputModel`、`LessonSpeakingModel`
/// 与单元测试确定性验证 EMA 平滑、自适应柱数与无障碍降级高度。
enum AppVoiceWaveformMath {
    /// 方案 B 8.3 节规定的轻量指数移动平均（EMA）平滑权重：
    /// `smoothed = previous * 0.35 + raw * 0.65`，既过滤麦克风瞬时毛刺又保持人声起落灵敏。
    static let emaPreviousWeight: Float = 0.35
    static let emaCurrentWeight: Float = 0.65

    /// 波形柱宽、间距与自适应数量区间（24～36 根，静音基底最小高 4pt）。
    static let defaultBarWidth: CGFloat = 3
    static let defaultBarSpacing: CGFloat = 3
    static let defaultMinBarHeight: CGFloat = 4
    static let minimumBarCount: Int = 24
    static let maximumBarCount: Int = 36

    /// 计算单步 EMA 平滑电平，自动过滤 NaN / Inf 并钳制在 `0...1`。
    static func emaSmooth(previous: Float, raw: Float) -> Float {
        let safePrevious: Float = previous.isFinite ? min(1, max(0, previous)) : 0
        let safeRaw: Float = raw.isFinite ? min(1, max(0, raw)) : 0
        let blended = safePrevious * emaPreviousWeight + safeRaw * emaCurrentWeight
        return min(1, max(0, blended))
    }

    /// 根据可用渲染宽度计算自适应柱数（钳制在 `24...36` 之间）。
    static func barCount(
        forWidth width: CGFloat,
        barWidth: CGFloat = defaultBarWidth,
        spacing: CGFloat = defaultBarSpacing,
        minBars: Int = minimumBarCount,
        maxBars: Int = maximumBarCount
    ) -> Int {
        guard width.isFinite, width > 0, barWidth > 0, spacing >= 0 else {
            return minBars
        }
        let step = barWidth + spacing
        let rawCount = Int(floor((width + spacing) / step))
        return min(maxBars, max(minBars, rawCount))
    }

    /// 将原始采样数组（通常为 24 柱）线性重采样到目标柱数 `count`，所有非有限值安全归零。
    static func resampledLevels(_ levels: [Float], count: Int) -> [Float] {
        let targetCount = max(1, count)
        guard !levels.isEmpty else {
            return Array(repeating: 0, count: targetCount)
        }
        if levels.count == targetCount {
            return levels.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
        }
        let maxSourceIndex = levels.count - 1
        return (0..<targetCount).map { index in
            let ratio = targetCount > 1 ? Float(index) / Float(targetCount - 1) : 0
            let sourcePosition = ratio * Float(maxSourceIndex)
            let low = Int(floor(sourcePosition))
            let high = min(maxSourceIndex, low + 1)
            let fraction = sourcePosition - Float(low)
            let lowValue: Float = levels[low].isFinite ? min(1, max(0, levels[low])) : 0
            let highValue: Float = levels[high].isFinite ? min(1, max(0, levels[high])) : 0
            return min(1, max(0, lowValue + (highValue - lowValue) * fraction))
        }
    }

    /// 计算单根波形柱的绘制高度：
    /// - 正常态：在 `[minHeight, maxHeight]` 间连续平滑映射音量；
    /// - 开启「减弱动态效果」时：降级为 3 档静态低振幅阶梯（不闪烁），同时仍保留有无声音的清晰反馈。
    static func barHeight(
        level: Float,
        maxHeight: CGFloat,
        minHeight: CGFloat = defaultMinBarHeight,
        reduceMotion: Bool
    ) -> CGFloat {
        let safeMax = max(minHeight, maxHeight)
        let clamped: Float = level.isFinite ? min(1, max(0, level)) : 0
        if reduceMotion {
            // 降级为低振幅三档阶梯，避免高频剧烈跳动引起前庭不适。
            let stepRatio: CGFloat
            if clamped < 0.15 {
                stepRatio = 0.08
            } else if clamped < 0.50 {
                stepRatio = 0.24
            } else {
                stepRatio = 0.42
            }
            return minHeight + (safeMax - minHeight) * stepRatio
        }
        return minHeight + CGFloat(clamped) * (safeMax - minHeight)
    }
}

/// 统一实时波形组件（AI 聊天录音与课文逐句跟读双入口复用）：
/// 使用 SwiftUI `Canvas` 直接单次绘制 `24～36` 根等宽圆角竖条，
/// 彻底避免 20Hz 高频更新时几十个独立 `Capsule` 视图反复触发 SwiftUI 布局 Diff 掉帧。
struct AppVoiceWaveformView: View {
    let levels: [Float]
    var tint: Color = Tokens.Colors.onPrimary
    var barWidth: CGFloat = AppVoiceWaveformMath.defaultBarWidth
    var spacing: CGFloat = AppVoiceWaveformMath.defaultBarSpacing
    var minBarHeight: CGFloat = AppVoiceWaveformMath.defaultMinBarHeight
    var height: CGFloat = 44

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Canvas { context, size in
            let count = AppVoiceWaveformMath.barCount(
                forWidth: size.width,
                barWidth: barWidth,
                spacing: spacing
            )
            let samples = AppVoiceWaveformMath.resampledLevels(levels, count: count)
            let totalWidth = CGFloat(count) * barWidth + CGFloat(max(0, count - 1)) * spacing
            let startX = max(0, (size.width - totalWidth) / 2)
            let maxBarHeight = max(minBarHeight, size.height - 4)

            for index in 0..<count {
                let sample = samples[index]
                let barHeight = AppVoiceWaveformMath.barHeight(
                    level: sample,
                    maxHeight: maxBarHeight,
                    minHeight: minBarHeight,
                    reduceMotion: reduceMotion
                )
                let x = startX + CGFloat(index) * (barWidth + spacing)
                let y = (size.height - barHeight) / 2
                let rect = CGRect(x: x, y: y, width: barWidth, height: barHeight)
                let cornerRadius = barWidth / 2
                let path = Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous)
                // 静音柱略微柔和，发声柱全实色，视觉层次更自然。
                let barOpacity: Double = reduceMotion ? 0.85 : (0.55 + Double(sample) * 0.45)
                context.fill(path, with: .color(tint.opacity(barOpacity)))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// 录音麦克风 2.0 秒呼吸光晕组件（正式消费 `Tokens.Motion.recordingPulse`）：
/// - 正常激活态以 `Tokens.Motion.recordingPulseDuration`（2.0 秒）周期柔和扩缩，
///   并轻微叠加实时音量幅度增强“正在收音”的呼吸感（注意：光晕绝不代表识别进度或评分）；
/// - 开启系统「减弱动态效果」或 App 不在前台时自动暂停动画，仅保留静态柔和轮廓环。
struct AppRecordingPulseHalo: View {
    let isActive: Bool
    var level: Float = 0
    var color: Color = Tokens.Colors.primary
    var baseSize: CGFloat = 80
    var maxExpansion: CGFloat = 28

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let paused = AppMotionPolicy.shouldPausePulse(
            reduceMotion: reduceMotion,
            isSceneActive: scenePhase == .active
        ) || !isActive

        TimelineView(.animation(paused: paused)) { context in
            let safeLevel: Double = level.isFinite ? Double(min(1, max(0, level))) : 0
            // 注意：`TimelineView` 的尾随闭包带有 `@ViewBuilder` 属性，
            // 直接在里面写 `if ... else ...` 给变量赋值时，编译器会把分支语句当作子视图去解析，
            // 而赋值表达式结果是 `Void`（不遵守 `View` 协议），会导致 `buildExpression` 编译报错。
            // 用立即执行的普通闭包计算常量 `phase`，可以让其中的 `if` 分支脱离 `@ViewBuilder` 规则。
            let phase: Double = { () -> Double in
                if paused {
                    return 0
                }
                // 使用 2.0s 呼吸周期的正弦波实现平滑 `easeInOut` 往复扩缩。
                let period = max(0.5, Tokens.Motion.recordingPulseDuration)
                let t = context.date.timeIntervalSinceReferenceDate
                let angle = (t.truncatingRemainder(dividingBy: period) / period) * .pi * 2
                return (1 - cos(angle)) * 0.5
            }()

            let outerScale: CGFloat = isActive
                ? (reduceMotion ? 1.12 : (1.0 + CGFloat(phase * 0.22 + safeLevel * 0.14)))
                : 1.0
            let innerScale: CGFloat = isActive
                ? (reduceMotion ? 1.06 : (1.0 + CGFloat(phase * 0.12 + safeLevel * 0.08)))
                : 1.0
            let outerOpacity: Double = isActive
                ? (reduceMotion ? 0.16 : (0.10 + (1 - phase) * 0.16))
                : 0
            let innerOpacity: Double = isActive
                ? (reduceMotion ? 0.22 : (0.16 + (1 - phase) * 0.18))
                : 0

            ZStack {
                Circle()
                    .fill(color.opacity(outerOpacity))
                    .frame(width: baseSize + maxExpansion, height: baseSize + maxExpansion)
                    .scaleEffect(outerScale)

                Circle()
                    .fill(color.opacity(innerOpacity))
                    .frame(width: baseSize + maxExpansion * 0.5, height: baseSize + maxExpansion * 0.5)
                    .scaleEffect(innerScale)
            }
            // 呼吸光晕属于纯视觉装饰，不能抢占或扩大下方录音按钮的点击热区。
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

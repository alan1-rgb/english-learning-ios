import SwiftUI

/// English Tree 的横向圆端进度条与缺口圆环，只借用形态；所有颜色均来自 Speaker。
/// 集中接管 ProgressView 后，页面仍负责原来的加载状态、文案和进度值，不改变网络请求。
struct AppProgressViewStyle: ProgressViewStyle {
    var tint: Color = Tokens.Colors.primary
    var track: Color = Tokens.Colors.surfaceBlue

    func makeBody(configuration: Configuration) -> some View {
        if let fraction = configuration.fractionCompleted {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                configuration.label
                GeometryReader { geometry in
                    // 防止非有限值或接口越界值生成负宽度；0% 时不画填充，100% 时恰好填满。
                    let progress = fraction.isFinite ? min(max(fraction, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(track)
                        Capsule().fill(tint)
                            .frame(width: geometry.size.width * progress)
                    }
                }
                // 节点 0:8131 的轨道实测高 8，正好复用现有 xs；宽度随容器变化。
                .frame(height: Tokens.Spacing.xs)
                .accessibilityHidden(true)
                configuration.currentValueLabel
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(Text((fraction.isFinite ? min(max(fraction, 0), 1) : 0).formatted(.percent.precision(.fractionLength(0)))))
        } else {
            HStack(spacing: Tokens.Spacing.xs) {
                AppLoader(tint: tint)
                configuration.label
                configuration.currentValueLabel
            }
            .accessibilityElement(children: .combine)
            // 无文案的按钮内加载圈也有可读状态，不覆盖调用方提供的业务标签。
            .accessibilityValue("正在加载")
        }
    }
}

/// 只表达“工作尚未完成”，圆环旋转角度不代表下载或 AI 生成百分比。
private struct AppLoader: View {
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // TimelineView 不创建永久运行的 Task；退到后台或开启减弱动态效果时暂停刷新。
        // Figma 没有动画时长：复用现有转场时长构成一圈，明确是 iOS 动画适配。
        TimelineView(.animation(paused: reduceMotion || scenePhase != .active)) { context in
            let duration = Tokens.Motion.pageTransitionDuration * 4
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: duration) / duration
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(tint, style: StrokeStyle(lineWidth: Tokens.Spacing.xxs, lineCap: .round))
                .padding(Tokens.Spacing.xxs)
                .rotationEffect(.degrees(reduceMotion ? 0 : phase * 360))
        }
        // 精确圆环尺寸未读到，复用 24pt 间距令牌；不把此适配尺寸标成 Figma 实测。
        .frame(width: Tokens.Spacing.xl, height: Tokens.Spacing.xl)
        .accessibilityHidden(true)
    }
}

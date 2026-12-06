import SwiftUI

/// 参考 ai-loader-1-67.png 的暖色双星与柔光，只在等待正文时使用；没有逐帧图片或外部动画依赖。
/// 减弱动态效果开启时保留静态星形和文字，VoiceOver 也能知道当前正在等待回复。
struct ChatWaitingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glowing = false

    var body: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.20))
                    .frame(width: 40, height: 40)
                    .blur(radius: 9)
                Image(systemName: "sparkle")
                    .font(.system(size: 22))
                    .offset(x: 5, y: 5)
                Image(systemName: "sparkle")
                    .font(.system(size: 13))
                    .offset(x: -8, y: -10)
            }
            .foregroundStyle(Color.orange)
            .frame(width: 44, height: 44)
            .scaleEffect(glowing && !reduceMotion ? 1.08 : 0.92)
            .opacity(glowing && !reduceMotion ? 1 : 0.7)
            .animation(reduceMotion ? nil : .easeInOut(duration: 1.3).repeatForever(autoreverses: true), value: glowing)
            .accessibilityHidden(true)
            Text("AI 正在思考…")
                .foregroundStyle(Tokens.Colors.textSecondary)
        }
        .onAppear { glowing = true }
        .onDisappear { glowing = false }
        .accessibilityElement(children: .combine)
    }
}

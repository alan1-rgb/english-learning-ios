import SwiftUI

/// 等待 AI 正文时也使用 English Tree 圆环加载形态，配色统一使用 Speaker。
/// 这是不定量的等待状态；不虚构生成百分比，原来的发送/流式状态判断仍由父视图负责。
struct ChatWaitingView: View {
    var body: some View {
        ProgressView("AI 正在思考…")
            .progressViewStyle(AppProgressViewStyle())
            .foregroundStyle(Tokens.Colors.textPrimary)
    }
}

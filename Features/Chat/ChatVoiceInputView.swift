import SwiftUI

/// 输入栏永远只占一行；录音状态、服务器提示和重试全部交给消息气泡或根层浮层。
/// UIKit 按钮留在固定位置，录音开始和结束都不替换接收触摸的控件。
@MainActor
struct ChatVoiceInputView: View {
    @ObservedObject var model: ChatVoiceInputModel

    var body: some View {
        ChatHoldToTalkButton(model: model)
            .frame(maxWidth: .infinity)
            .frame(height: ChatHoldToTalkButton.height)
            // 使用不参与尺寸计算的背景 GeometryReader 上报按钮全局坐标，绝不改变 UIKit 按钮尺寸与触摸归属。
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: ChatRecordingAnchorFrameKey.self,
                        value: proxy.frame(in: .global)
                    )
                }
            }
            .accessibilityIdentifier("chat.voice.input")
    }
}

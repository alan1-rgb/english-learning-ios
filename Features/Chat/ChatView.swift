import SwiftUI

/// 对话模块占位；当前不连接服务、不发送消息，也不显示虚构的聊天记录。
struct ChatView: View {
    var body: some View {
        PlaceholderPage(title: "对话", message: "暂无对话内容。")
    }
}

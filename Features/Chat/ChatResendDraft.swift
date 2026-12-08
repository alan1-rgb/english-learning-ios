import Foundation

/// 编辑重发复制原轮次的输入资料，不修改历史，也不复用原轮次的幂等键。
/// 发音点评必须直接取原始字段；suggestions 可能已为避免重复展示而隐藏了它们。
struct ChatResendDraft {
    let id = UUID()
    let text: String
    let audioID: String
    let images: [ChatImage]
    let localImageData: [String: Data]
    let pronunciationFeedback: String?
    let pronunciationIssues: [ChatPronunciationIssue]

    init?(turn: ChatTurnState) {
        guard let audioID = turn.audioID else { return nil }
        self.audioID = audioID
        text = turn.userMessage.text
        images = turn.userMessage.images
        localImageData = turn.localImageData
        // 未确认的重发轮次没有 transcription；再次编辑时从它保留的重发快照取回点评。
        pronunciationFeedback = turn.serverTurn?.pronunciationFeedback
            ?? turn.resendDraft?.pronunciationFeedback ?? turn.transcription?.pronunciationFeedback
        pronunciationIssues = turn.serverTurn?.pronunciationIssues
            ?? turn.resendDraft?.pronunciationIssues ?? turn.transcription?.pronunciationIssues ?? []
    }

    /// 仅用于本机草稿/乐观气泡的点评展示；请求只带 audioId，服务器据此复用可信点评。
    var suggestions: ChatSuggestions {
        ChatSuggestions(language: nil, pronunciation: pronunciationFeedback, issues: pronunciationIssues)
    }
}

import Foundation

/// 界面状态与服务端保存状态分开：服务器的 pending 可能还在等待，也可能正在输出正文。
/// 本地 id 保持不变，收到正式轮次 ID 后更新 serverTurn，避免 SwiftUI 把同一气泡当成新消息。
struct ChatTurnState: Identifiable {
    enum Status { case pending, streaming, done, failed }

    let id: String
    // 语音先占位，转写成功后在同一轮次回填，消息 ID 和滚动位置保持不变。
    var input: String
    var isTranscribing = false
    var idempotencyKey: UUID?
    let localCreatedAt: String
    var serverTurn: ChatTurn?
    var status: Status
    var reply: String
    var suggestion: String?
    var failureMessage: String?
    // 折叠属于每一轮的展示状态；流式更新只换内容，不会自动展开建议。
    var showsSuggestions = false
    // GET 已展示同文新轮次时，只隐藏重复的乐观用户气泡；请求键仍保留，不能凭正文确认归属。
    var hidesUserMessage = false
    // 回合与输入面板通过引用交接文件；网络失败保留文件，正式完成后才释放。
    var recording: ChatRecordingFile?
    var localAudioID: String?
    var transcription: ChatTranscription?
    // 语言与重发附件在点击发送时固定，后续编辑草稿或切换偏好不能改动失败请求。
    var replyLanguage: ChatReplyLanguage = .english
    var resendDraft: ChatResendDraft?
    // 上传成功的有序引用永久属于原请求；JPEG 仅用于本地预览，正式完成后可以释放。
    var localImages: [ChatImage] = []
    var localImageData: [String: Data] = [:]

    init(text: String, key: UUID, attachments: [ChatImageAttachment]) {
        self.init(text: text, key: key)
        localImages = attachments.compactMap(\.reference)
        for attachment in attachments {
            if let image = attachment.reference, !attachment.payload.data.isEmpty {
                localImageData[image.id] = attachment.payload.data
            }
        }
    }

    /// 重发使用新的输入文字和图片草稿，但音频引用及其点评仍来自原录音。
    init(text: String, key: UUID, attachments: [ChatImageAttachment], resendDraft: ChatResendDraft?,
         replyLanguage: ChatReplyLanguage) {
        self.init(text: text, key: key, attachments: attachments)
        self.resendDraft = resendDraft
        self.replyLanguage = replyLanguage
        localAudioID = resendDraft?.audioID
    }

    init(text: String, key: UUID, recording: ChatRecordingFile, transcription: ChatTranscription) {
        self.init(text: text, key: key)
        self.recording = recording
        localAudioID = recording.audioID
        self.transcription = transcription
    }

    init(text: String, key: UUID) {
        id = "local-\(key.uuidString)"
        input = text
        idempotencyKey = key
        localCreatedAt = ISO8601DateFormatter().string(from: Date())
        status = .pending
        reply = ""
    }

    init(turn: ChatTurn) {
        id = turn.id
        input = turn.userText
        idempotencyKey = nil
        localCreatedAt = turn.createdAt
        status = .pending
        reply = ""
        restore(turn)
    }

    var serverID: String? { serverTurn?.id }
    var audioID: String? { serverTurn?.audioId ?? localAudioID }
    var createdAt: String { serverTurn?.createdAt ?? localCreatedAt }
    var userMessage: ChatUserMessage {
        var message = serverTurn?.userMessage ?? ChatUserMessage(
            text: input, audioId: localAudioID, images: localImages, createdAt: createdAt
        )
        message.localImageData = localImageData
        return message
    }
    var suggestions: ChatSuggestions {
        ChatSuggestions(language: suggestion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? suggestion : nil,
                        pronunciation: serverTurn == nil
                            ? (resendDraft?.pronunciationFeedback ?? transcription?.pronunciationFeedback)
                            : serverTurn?.suggestions.pronunciation,
                        issues: serverTurn?.pronunciationIssues ?? resendDraft?.pronunciationIssues
                            ?? transcription?.pronunciationIssues ?? [])
    }

    /// GET 和 completed 事件都是正式快照；用服务端全文替换 delta，不能再把全文追加一遍。
    mutating func restore(_ turn: ChatTurn) {
        serverTurn = turn
        hidesUserMessage = false
        reply = turn.reply ?? ""
        suggestion = turn.suggestion
        failureMessage = nil
        switch turn.status {
        case .pending: status = .pending
        case .completed:
            status = .done
            // 服务端已完成且保有音频，释放本机备份；失败和 pending 仍保留用于恢复。
            recording = nil
            transcription = nil
            localImageData = [:]
        case .failed: status = .failed
        }
    }
}

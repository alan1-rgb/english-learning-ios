import Foundation

/// 界面状态与服务端保存状态分开：服务器的 pending 可能还在等待，也可能正在输出正文。
/// 本地 id 保持不变，收到正式轮次 ID 后更新 serverTurn，避免 SwiftUI 把同一气泡当成新消息。
struct ChatTurnState: Identifiable {
    enum Status { case pending, streaming, done, failed }

    let id: String
    let input: String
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
    var createdAt: String { serverTurn?.createdAt ?? localCreatedAt }
    var userMessage: ChatUserMessage {
        serverTurn?.userMessage ?? ChatUserMessage(text: input, audioId: nil, images: [], createdAt: createdAt)
    }
    var suggestions: ChatSuggestions {
        ChatSuggestions(language: suggestion?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? suggestion : nil,
                        pronunciation: serverTurn?.suggestions.pronunciation,
                        issues: serverTurn?.pronunciationIssues ?? [])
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
        case .completed: status = .done
        case .failed: status = .failed
        }
    }
}

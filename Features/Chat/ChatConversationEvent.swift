import Foundation

/// events 订阅和发送回复的 SSE 是两种协议。订阅的 text 已是正文，不再解析内层 JSON。
/// seq 使用 Int64 保存服务端 long，避免经浮点数转换后丢失大整数精度。
enum ChatConversationEvent {
    case ready(seq: Int64, reset: Bool)
    case turn(seq: Int64, value: ChatTurn)
    case delta(seq: Int64, turnID: String, text: String)

    var sequence: Int64 {
        switch self {
        case .ready(let seq, _), .turn(let seq, _), .delta(let seq, _, _): return seq
        }
    }

    static func parse(_ event: SSEEvent) throws -> ChatConversationEvent {
        struct Ready: Decodable { let seq: Int64; let reset: Bool }
        struct Turn: Decodable { let seq: Int64; let turn: ChatTurn }
        struct Delta: Decodable { let seq: Int64; let turnId: String; let text: String }
        let decoder = JSONDecoder()
        let data = Data(event.data.utf8)
        switch event.event {
        case "ready":
            let value = try decoder.decode(Ready.self, from: data)
            guard (0...9_007_199_254_740_991).contains(value.seq) else { throw APIError.invalidResponse }
            return .ready(seq: value.seq, reset: value.reset)
        case "turn-created", "turn-completed", "turn-failed":
            let value = try decoder.decode(Turn.self, from: data)
            let expected: ChatTurn.Status = event.event == "turn-created" ? .pending
                : event.event == "turn-completed" ? .completed : .failed
            guard (1...9_007_199_254_740_991).contains(value.seq), !value.turn.id.isEmpty, value.turn.status == expected else {
                throw APIError.invalidResponse
            }
            return .turn(seq: value.seq, value: value.turn)
        case "turn-delta":
            let value = try decoder.decode(Delta.self, from: data)
            guard (1...9_007_199_254_740_991).contains(value.seq), !value.turnId.isEmpty else { throw APIError.invalidResponse }
            // 空 text 是新一次生成尝试的重置信号，不能当作无效消息忽略。
            return .delta(seq: value.seq, turnID: value.turnId, text: value.text)
        default:
            throw APIError.invalidResponse
        }
    }
}

/// 服务端只新增轮次并发布终态；重试沿用原 ID，不发布 pending 回退事件。
/// 合并 GET、订阅和发送 result 时保留所有 ID，并只让正式状态前进，防止迟到的快照擦掉新消息。
extension ChatConversationDetail {
    func merging(_ incoming: ChatConversationDetail) -> ChatConversationDetail {
        let summary = (ChatTimestamp.date(updatedAt) ?? .distantPast)
            > (ChatTimestamp.date(incoming.updatedAt) ?? .distantPast) ? self : incoming
        return ChatConversationDetail(
            id: id, scenarioId: summary.scenarioId, title: summary.title, scenario: summary.scenario,
            goal: summary.goal, createdAt: summary.createdAt, updatedAt: summary.updatedAt,
            turns: Self.mergeTurns(turns, incoming.turns)
        )
    }

    func merging(_ turn: ChatTurn) -> ChatConversationDetail {
        let timestamp = (ChatTimestamp.date(turn.createdAt) ?? .distantPast)
            > (ChatTimestamp.date(updatedAt) ?? .distantPast) ? turn.createdAt : updatedAt
        return ChatConversationDetail(
            id: id, scenarioId: scenarioId, title: title, scenario: scenario, goal: goal,
            createdAt: createdAt, updatedAt: timestamp, turns: Self.mergeTurns(turns, [turn])
        )
    }

    private static func mergeTurns(_ current: [ChatTurn], _ incoming: [ChatTurn]) -> [ChatTurn] {
        var byID: [String: ChatTurn] = [:]
        func rank(_ status: ChatTurn.Status) -> Int {
            switch status { case .pending: return 0; case .failed: return 1; case .completed: return 2 }
        }
        for turn in current + incoming {
            if let previous = byID[turn.id], rank(previous.status) >= rank(turn.status) { continue }
            byID[turn.id] = turn
        }
        return byID.values.sorted { left, right in
            let lhs = ChatTimestamp.date(left.createdAt) ?? .distantPast
            let rhs = ChatTimestamp.date(right.createdAt) ?? .distantPast
            if lhs != rhs { return lhs < rhs }
            // 同一毫秒的十进制轮次 ID 按数值顺序排列；numeric 比较不需要把 ID 转成浮点数。
            return left.id.compare(right.id, options: [.numeric, .literal]) == .orderedAscending
        }
    }
}

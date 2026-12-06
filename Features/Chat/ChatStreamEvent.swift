import Foundation

/// POST SSE 的 data 仍是一段 JSON；先校验外层事件，再将 delta.text 交给正文预览解析器。
/// 未知事件不能静默跳过，否则协议变化可能把失败连接误认为已完成。
enum ChatStreamEvent {
    case delta(String)
    case reset
    case result(ChatConversationDetail)
    case failure(APIError)

    static func parse(_ event: SSEEvent) throws -> ChatStreamEvent {
        let data = Data(event.data.utf8)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError.invalidResponse
        }
        switch event.event {
        case "delta":
            guard Set(object.keys) == ["text"], let text = object["text"] as? String else {
                throw APIError.invalidResponse
            }
            return .delta(text)
        case "reset":
            guard object.isEmpty else { throw APIError.invalidResponse }
            return .reset
        case "result":
            return .result(try JSONDecoder().decode(ChatConversationDetail.self, from: data))
        case "error":
            guard Set(object.keys) == ["code", "message"],
                  let code = object["code"] as? String, let message = object["message"] as? String else {
                throw APIError.invalidResponse
            }
            let status: Int
            switch code {
            case "UNAUTHENTICATED": status = 401
            case "INVALID_REQUEST", "INVALID_CONVERSATION_TEXT": status = 400
            case "CONVERSATION_NOT_FOUND": status = 404
            case "CONVERSATION_CONFLICT": status = 409
            case "FORBIDDEN": status = 403
            case "AI_NOT_CONFIGURED": status = 503
            default: status = 502
            }
            return .failure(.http(statusCode: status, code: code, message: message))
        default:
            throw APIError.invalidResponse
        }
    }
}

/// 只提取顶层 reply 字符串，不显示 JSON 语法或 suggestion，也不通过正则猜测转义引号。
/// 解析器保留跨 delta 的字符串状态，\u 转义与代理对未齐时不会输出半个字符。
struct ChatStreamPreview {
    private enum Phase { case start, key, colon, value, afterValue, end }
    private var phase = Phase.start
    private var key = ""
    private var token: [UInt8] = []
    private var inString = false
    private var escaped = false
    private var readingKey = false
    private var literal = ""
    private var seenKeys: Set<String> = []
    private(set) var reply = ""
    private var receivedBytes = 0

    mutating func append(_ text: String) throws -> String {
        receivedBytes += text.utf8.count
        // 预览只在内存存在；异常流不能让未闭合字符串无限增长。
        guard receivedBytes <= 1_048_576 else { throw APIError.invalidResponse }
        for byte in text.utf8 {
            if inString {
                token.append(byte)
                if escaped { escaped = false; continue }
                if byte == 92 { escaped = true; continue }
                if byte == 34 {
                    let value = try JSONDecoder().decode(String.self, from: Data(token))
                    inString = false
                    if readingKey {
                        guard !seenKeys.contains(value) else { throw APIError.invalidResponse }
                        seenKeys.insert(value)
                        key = value
                        phase = .colon
                    } else {
                        if key == "reply" { reply = value }
                        phase = .afterValue
                    }
                    token.removeAll(keepingCapacity: true)
                }
                continue
            }
            if !literal.isEmpty {
                if byte >= 97 && byte <= 122 { literal.append(Character(UnicodeScalar(byte))); continue }
                guard literal == "null", key != "reply" else { throw APIError.invalidResponse }
                literal = ""
                phase = .afterValue
            }
            if [9, 10, 13, 32].contains(byte) { continue }
            switch phase {
            case .start:
                guard byte == 123 else { throw APIError.invalidResponse }
                phase = .key
            case .key:
                guard byte == 34 else { throw APIError.invalidResponse }
                beginString(isKey: true)
            case .colon:
                guard byte == 58 else { throw APIError.invalidResponse }
                phase = .value
            case .value:
                if byte == 34 { beginString(isKey: false) }
                else if byte == 110 { literal = "n" }
                else { throw APIError.invalidResponse }
            case .afterValue:
                if byte == 44 { phase = .key }
                else if byte == 125 { phase = .end }
                else { throw APIError.invalidResponse }
            case .end:
                throw APIError.invalidResponse
            }
        }
        if inString && !readingKey && key == "reply" { reply = try partialString() }
        return reply
    }

    private mutating func beginString(isKey: Bool) {
        inString = true
        readingKey = isKey
        escaped = false
        token = [34]
    }

    private func partialString() throws -> String {
        var cursor = 1
        var safeEnd = 1
        while cursor < token.count {
            if token[cursor] != 92 {
                cursor += 1
                safeEnd = cursor
                continue
            }
            guard cursor + 1 < token.count else { break }
            if token[cursor + 1] != 117 {
                guard [34, 47, 92, 98, 102, 110, 114, 116].contains(token[cursor + 1]) else {
                    throw APIError.invalidResponse
                }
                cursor += 2
                safeEnd = cursor
                continue
            }
            guard cursor + 6 <= token.count else { break }
            let first = try hex(at: cursor + 2)
            if (0xD800...0xDBFF).contains(first) {
                // JSON 的 emoji 可能由两个 \uXXXX 组成，必须等低代理项到齐再解码。
                guard cursor + 12 <= token.count else { break }
                guard token[cursor + 6] == 92, token[cursor + 7] == 117,
                      (0xDC00...0xDFFF).contains(try hex(at: cursor + 8)) else {
                    throw APIError.invalidResponse
                }
                cursor += 12
            } else {
                guard !(0xDC00...0xDFFF).contains(first) else { throw APIError.invalidResponse }
                cursor += 6
            }
            safeEnd = cursor
        }
        return try JSONDecoder().decode(String.self, from: Data(Array(token.prefix(safeEnd)) + [34]))
    }

    private func hex(at index: Int) throws -> UInt16 {
        guard let value = UInt16(String(decoding: token[index..<(index + 4)], as: UTF8.self), radix: 16) else {
            throw APIError.invalidResponse
        }
        return value
    }
}

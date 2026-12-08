import Foundation

/// 对齐 Web grammarStreamPreview：生成过程中只展示三个已知字段中的文字，不显示 JSON 键或括号。
/// 这是临时预览，完整结果仍需独立校验；遇到未知字段或坏格式就停止预览，不猜测修复 JSON。
struct LessonExplanationPreview {
    private enum Phase { case start, key, colon, value, arrayValue, arrayNext, next, done, invalid }
    private var phase = Phase.start
    private var key = ""
    private var readingString = false
    private var readingKey = false
    private var escape = ""
    private var highSurrogate: UInt32?
    private var contents: [String] = []

    mutating func append(_ delta: String) -> String {
        for scalar in delta.unicodeScalars { consume(scalar) }
        return contents.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private mutating func consume(_ scalar: UnicodeScalar) {
        guard phase != .invalid else { return }
        if readingString { consumeString(scalar); return }
        if [9, 10, 13, 32].contains(scalar.value) { return }
        switch phase {
        case .start: phase = scalar == "{" ? .key : .invalid
        case .key:
            if scalar == "\"" { key = ""; beginString(isKey: true) }
            else { phase = scalar == "}" ? .done : .invalid }
        case .colon:
            phase = scalar == ":" && ["structure", "grammarPoints", "pitfalls"].contains(key) ? .value : .invalid
        case .value:
            if key == "structure", scalar == "\"" { beginString(isKey: false) }
            else { phase = key != "structure" && scalar == "[" ? .arrayValue : .invalid }
        case .arrayValue:
            if scalar == "\"" { beginString(isKey: false) }
            else { phase = scalar == "]" ? .next : .invalid }
        case .arrayNext: phase = scalar == "," ? .arrayValue : scalar == "]" ? .next : .invalid
        case .next: phase = scalar == "," ? .key : scalar == "}" ? .done : .invalid
        case .done: phase = .invalid
        case .invalid: break
        }
    }

    private mutating func beginString(isKey: Bool) {
        readingString = true
        readingKey = isKey
        if !isKey { contents.append("") }
    }

    private mutating func appendText(_ text: String) {
        if readingKey { key += text }
        else { contents[contents.count - 1] += text }
    }

    private mutating func consumeString(_ scalar: UnicodeScalar) {
        if escape == "\\" {
            if scalar == "u" { escape += "u"; return }
            let escapes: [UnicodeScalar: String] = ["\"": "\"", "\\": "\\", "/": "/",
                "b": "\u{0008}", "f": "\u{000C}", "n": "\n", "r": "\r", "t": "\t"]
            guard let text = escapes[scalar], highSurrogate == nil else { phase = .invalid; return }
            appendText(text)
            escape = ""
        } else if !escape.isEmpty {
            guard "0123456789abcdefABCDEF".unicodeScalars.contains(scalar) else { phase = .invalid; return }
            escape.unicodeScalars.append(scalar)
            if escape.count == 6 {
                let value = UInt32(escape.dropFirst(2), radix: 16)!
                escape = ""
                if let high = highSurrogate {
                    guard (0xDC00...0xDFFF).contains(value),
                          let combined = UnicodeScalar(0x10000 + (high - 0xD800) * 0x400 + value - 0xDC00) else {
                        phase = .invalid; return
                    }
                    highSurrogate = nil
                    appendText(String(combined))
                } else if (0xD800...0xDBFF).contains(value) {
                    // 高代理项可能位于 delta 末尾，等下一个完整低代理项到达后才显示 emoji。
                    highSurrogate = value
                } else if let decoded = UnicodeScalar(value) { appendText(String(decoded)) }
                else { phase = .invalid }
            }
        } else if scalar == "\\" { escape = "\\" }
        else if scalar == "\"", highSurrogate == nil {
            readingString = false
            phase = readingKey ? .colon : key == "structure" ? .next : .arrayNext
        } else if scalar.value < 32 || highSurrogate != nil { phase = .invalid }
        else { appendText(String(scalar)) }
    }
}

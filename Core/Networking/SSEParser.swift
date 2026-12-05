import Foundation

/// data 保留原始文本，是否将它进一步解码成 JSON 由调用方决定。
struct SSEEvent: Equatable, Sendable {
    let event: String
    let data: String
}

/// 按字节积累完整行，再按空行组装事件，不能把一次网络回调当成一整行。
/// 这样即使 UTF-8 中文字符、CRLF 或 data 字段被拆在不同网络数据块中，也不会提前解码。
struct SSEParser {
    private var lineBytes: [UInt8] = []
    private var previousWasCR = false
    private var isFirstLine = true
    private var eventName = ""
    private var dataLines: [String] = []

    mutating func consume(_ byte: UInt8) -> SSEEvent? {
        if previousWasCR {
            previousWasCR = false
            if byte == 0x0A {
                // CR 已经结束上一行；紧随其后的 LF 属于同一个换行符，不代表空行。
                return nil
            }
        }
        if byte == 0x0D {
            previousWasCR = true
            return consumeLine()
        }
        if byte == 0x0A {
            return consumeLine()
        }
        lineBytes.append(byte)
        return nil
    }

    private mutating func consumeLine() -> SSEEvent? {
        defer { lineBytes.removeAll(keepingCapacity: true) }
        if isFirstLine {
            isFirstLine = false
            // UTF-8 BOM 只允许出现在流开头，直接按字节移除，避免字形簇影响协议分隔。
            if lineBytes.starts(with: [0xEF, 0xBB, 0xBF]) {
                lineBytes.removeFirst(3)
            }
        }
        if lineBytes.isEmpty {
            defer {
                eventName = ""
                dataLines.removeAll(keepingCapacity: true)
            }
            // data: 本身是合法的空字符串事件；只有完全没有 data 字段时才不派发。
            guard !dataLines.isEmpty else { return nil }
            return SSEEvent(
                event: eventName.isEmpty ? "message" : eventName,
                data: dataLines.joined(separator: "\n")
            )
        }
        // 冒号开头是心跳/注释行，不影响当前事件的数据。
        guard lineBytes.first != 0x3A else { return nil }
        // 冒号和空格都是协议规定的 ASCII 字节。不能按 Swift Character 分割：
        // 紧邻的 Unicode 组合标记可能与冒号组成一个字形簇，导致漏掉合法 data 字段。
        let separator = lineBytes.firstIndex(of: 0x3A) ?? lineBytes.endIndex
        let field = String(decoding: lineBytes[..<separator], as: UTF8.self)
        let valueStart = separator < lineBytes.endIndex ? separator + 1 : lineBytes.endIndex
        var valueBytes = lineBytes[valueStart...]
        if valueBytes.first == 0x20 {
            // SSE 只去掉冒号后紧邻的一个空格，其他空格属于业务数据。
            valueBytes = valueBytes.dropFirst()
        }
        let value = String(decoding: valueBytes, as: UTF8.self)
        switch field {
        case "event":
            eventName = value
        case "data":
            dataLines.append(value)
        default:
            // id/retry 和未知字段暂不使用，特别是 retry 不会触发客户端自动重连。
            break
        }
        return nil
    }
    // EOF 不会补造空行：断线时尚未由空行结束的事件必须丢弃，避免发送半条业务消息。
}

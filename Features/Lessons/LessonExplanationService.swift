import Foundation

/// 与 Web AiGrammarExplanation 的来源协议相同：只提交定位字段，原句由后端读取。
struct LessonExplanationService {
    private let client: APIClient

    init(client: APIClient) { self.client = client.scopedToCurrentSession() }

    func connect(_ target: LessonExplanationTarget) throws -> SSEConnection {
        guard let id = Int64(target.lessonId), id > 0, String(id) == target.lessonId,
              (1...100).contains(target.contentVersion), (0...199).contains(target.sentenceIndex),
              !target.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.invalidRequest("课文来源无效，请刷新课文后重试。")
        }
        // Web 明确发送两个空的练习字段；保留同样的五字段正文，避免混用练习和课文来源。
        let body = try JSONSerialization.data(withJSONObject: [
            "exerciseId": NSNull(), "exerciseVersion": NSNull(),
            "lessonId": target.lessonId, "contentVersion": target.contentVersion,
            "sentenceIndex": target.sentenceIndex
        ])
        return client.sseClient.connection(path: "api/v1/ai/grammar-explanations/stream", method: .post,
                                           body: body, timeout: 120)
    }
}

/// 最终结果与 Web 的三块内容一致；非 ready 状态也必须显示服务端提示并允许手动重试。
struct LessonExplanationContent: Decodable, Equatable {
    struct Explanation: Codable, Equatable {
        let structure: String
        let grammarPoints: [String]
        let pitfalls: [String]
    }
    let status: String
    let message: String
    let explanation: Explanation?
    let cached: Bool

    static func decode(_ data: Data) throws -> LessonExplanationContent {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["status", "message", "explanation", "cached"] else {
            throw APIError.invalidResponse
        }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard ["ready", "not_configured", "unavailable", "busy"].contains(value.status) else {
            throw APIError.invalidResponse
        }
        if value.status == "ready" {
            _ = try decodeExplanation(JSONSerialization.data(withJSONObject: object["explanation"] ?? NSNull(), options: [.fragmentsAllowed]))
        } else if value.explanation != nil || value.cached {
            throw APIError.invalidResponse
        }
        return value
    }

    static func decodeExplanation(_ data: Data) throws -> Explanation {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["structure", "grammarPoints", "pitfalls"] else {
            throw APIError.invalidResponse
        }
        let value = try JSONDecoder().decode(Explanation.self, from: data)
        func valid(_ text: String, maximum: Int) -> Bool {
            !strip(text).isEmpty && text.utf16.count <= maximum &&
                text.range(of: "\\p{Han}", options: .regularExpression) != nil
        }
        guard valid(value.structure, maximum: 2000),
              (1...8).contains(value.grammarPoints.count), (1...8).contains(value.pitfalls.count),
              (value.grammarPoints + value.pitfalls).allSatisfy({ valid($0, maximum: 500) }) else {
            throw APIError.invalidResponse
        }
        return Explanation(structure: strip(value.structure), grammarPoints: value.grammarPoints.map(strip),
                           pitfalls: value.pitfalls.map(strip))
    }

    /// 与 Web/Java String.strip 的空白集合对齐，避免 NBSP 等边界导致正常结果误判不一致。
    private static func strip(_ value: String) -> String {
        let spaces = CharacterSet(charactersIn: "\u{0009}\u{000A}\u{000B}\u{000C}\u{000D}\u{001C}\u{001D}\u{001E}\u{001F} \u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2008}\u{2009}\u{200A}\u{2028}\u{2029}\u{205F}\u{3000}")
        return value.trimmingCharacters(in: spaces)
    }

    func validate(raw: String, hasDelta: Bool) throws {
        guard status == "ready", hasDelta else { return }
        // 与 Web 一样只接受首个完整对象，允许对象外的说明/代码围栏，但不允许第二个对象或数组。
        var start: String.Index?
        var end: String.Index?
        var depth = 0
        var quoted = false
        var escaped = false
        for index in raw.indices {
            let character = raw[index]
            if quoted {
                if escaped { escaped = false }
                else if character == "\\" { escaped = true }
                else if character == "\"" { quoted = false }
                continue
            }
            if start == nil {
                if character == "{" { start = index; depth = 1 }
                else if "}[]".contains(character) { throw APIError.invalidResponse }
            } else if character == "\"" { quoted = true }
            else if character == "{" { depth += 1 }
            else if character == "}" {
                depth -= 1
                if depth == 0 { end = raw.index(after: index); break }
            }
        }
        guard let start = start, let end = end,
              !raw[end...].contains(where: { "{}[]".contains($0) }), let explanation = explanation else {
            throw APIError.invalidResponse
        }
        let streamed = try Self.decodeExplanation(Data(raw[start..<end].utf8))
        let final = try Self.decodeExplanation(JSONEncoder().encode(explanation))
        guard streamed == final else { throw APIError.invalidResponse }
    }
}

enum LessonExplanationEvent {
    case delta(String)
    case reset
    case result(LessonExplanationContent)
    case failure(APIError)

    static func parse(_ event: SSEEvent) throws -> LessonExplanationEvent {
        let data = Data(event.data.utf8)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError.invalidResponse
        }
        switch event.event {
        case "delta":
            guard Set(object.keys) == ["text"], let text = object["text"] as? String else { throw APIError.invalidResponse }
            return .delta(text)
        case "reset":
            guard object.isEmpty else { throw APIError.invalidResponse }
            return .reset
        case "result": return .result(try LessonExplanationContent.decode(data))
        case "error":
            guard Set(object.keys) == ["code", "message"], let code = object["code"] as? String,
                  let message = object["message"] as? String else { throw APIError.invalidResponse }
            // SSE 建连后 HTTP 已是 200，按业务码恢复错误语义，保持后端提示而不静默自动重试。
            let statuses = ["UNAUTHENTICATED": 401, "INVALID_REQUEST": 400, "LESSON_NOT_FOUND": 404,
                            "EXERCISE_NOT_FOUND": 404, "EXERCISE_VERSION_CONFLICT": 409,
                            "EXERCISE_NOT_ATTEMPTED": 403, "FORBIDDEN": 403, "AI_NOT_CONFIGURED": 503]
            return .failure(.http(statusCode: statuses[code] ?? 502, code: code, message: message))
        default: throw APIError.invalidResponse
        }
    }
}

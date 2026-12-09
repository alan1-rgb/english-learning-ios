import Foundation

/// 会话 ID 是 UUID，轮次 ID 是十进制字符串；两者都按原样保存，不转成浮点数。
/// 列表已经由服务器按 updatedAt 倒序、相同时间按 ID 升序排列，客户端不再排序。
struct ChatConversationSummary: Decodable, Identifiable {
    let id: String
    let scenarioId: String
    let title: String
    let scenario: String
    let goal: String
    let createdAt: String
    let updatedAt: String
}

struct ChatConversationDetail: Decodable, Identifiable {
    let id: String
    let scenarioId: String
    let title: String
    let scenario: String
    let goal: String
    let createdAt: String
    let updatedAt: String
    let turns: [ChatTurn]
}

struct ChatScenario: Decodable, Identifiable {
    let id: String
    let title: String
    let scenario: String
    let goal: String
}

/// 新建只依赖 configured；转写和看图不可用不应阻止纯文字会话的创建或历史阅读。
struct ChatCapabilities: Decodable {
    let configured: Bool
    let transcriptionAvailable: Bool
    let visionAvailable: Bool?
    // 新后端把慢速看图探测放到后台。旧后端没有此字段时为 nil，不影响语音与文字能力解码。
    let visionPending: Bool?
    let contextRounds: Int
    let maxTextLength: Int
}

struct ChatImage: Decodable, Identifiable {
    let id: String
    let url: String
    let contentType: String
}

struct ChatPronunciationIssue: Decodable {
    let word: String
    let issue: String
    let severity: String
}

/// 用户气泡使用单独的展示模型，里面没有发音点评字段，避免把点评误拼到转写正文。
struct ChatUserMessage {
    let text: String
    let audioId: String?
    let images: [ChatImage]
    let createdAt: String
    // 乐观气泡优先显示本次发送保留的 JPEG，上传后的服务端引用仍是 images 的唯一身份来源。
    // 历史消息保持空字典，继续走带 Bearer 的媒体下载，绝不直连 DTO 中的任意 URL。
    var localImageData: [String: Data] = [:]
}

/// Web 的最终 suggestion 已综合发音信息，不能再把原始发音字段追加一遍。
/// 尚无最终建议时（例如语音轮次失败），才用结构化字段兜底；它们仍只属于折叠的建议区。
struct ChatSuggestions {
    let language: String?
    let pronunciation: String?
    let issues: [ChatPronunciationIssue]

    init(language: String?, pronunciation: String?, issues: [ChatPronunciationIssue]) {
        let text = language.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        self.language = text
        self.pronunciation = text == nil ? pronunciation : nil
        self.issues = text == nil ? issues : []
    }

    var isEmpty: Bool { language == nil && pronunciation == nil && issues.isEmpty }
}

/// 后端的一项 turns 同时包含用户输入和 AI 回复，不是两项带 role 的消息。
struct ChatTurn: Decodable, Identifiable {
    enum Status: String, Decodable { case pending, completed, failed }

    let id: String
    let userText: String
    let reply: String?
    let suggestion: String?
    let status: Status
    let createdAt: String
    let images: [ChatImage]
    let audioId: String?
    let audioUrl: String?
    let replyLanguage: String
    let pronunciationFeedback: String?
    let pronunciationIssues: [ChatPronunciationIssue]

    private enum CodingKeys: String, CodingKey {
        case id, userText, reply, suggestion, status, createdAt, images, audioId, audioUrl
        case replyLanguage, pronunciationFeedback, pronunciationIssues
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        userText = try values.decode(String.self, forKey: .userText)
        reply = try values.decodeIfPresent(String.self, forKey: .reply)
        suggestion = try values.decodeIfPresent(String.self, forKey: .suggestion)
        status = try values.decode(Status.self, forKey: .status)
        createdAt = try values.decode(String.self, forKey: .createdAt)
        images = try values.decodeIfPresent([ChatImage].self, forKey: .images) ?? []
        audioId = try values.decodeIfPresent(String.self, forKey: .audioId)
        audioUrl = try values.decodeIfPresent(String.self, forKey: .audioUrl)
        replyLanguage = try values.decodeIfPresent(String.self, forKey: .replyLanguage) ?? "english"
        pronunciationFeedback = try values.decodeIfPresent(String.self, forKey: .pronunciationFeedback)
        // 新字段缺省、null 和 [] 都代表没有问题；数组已结构化，不能当 JSON 字符串再次解析。
        pronunciationIssues = try values.decodeIfPresent([ChatPronunciationIssue].self, forKey: .pronunciationIssues) ?? []
    }

    var userMessage: ChatUserMessage {
        ChatUserMessage(text: userText, audioId: audioId, images: images, createdAt: createdAt)
    }

    var suggestions: ChatSuggestions {
        ChatSuggestions(language: Self.nonempty(suggestion), pronunciation: Self.nonempty(pronunciationFeedback),
                        issues: pronunciationIssues)
    }

    var assistantText: String {
        switch status {
        case .completed: return Self.nonempty(reply) ?? "暂无 AI 回复。"
        case .pending: return "AI 回复处理中。下拉刷新可查看最新历史。"
        case .failed: return "此轮 AI 回复失败。"
        }
    }

    private static func nonempty(_ text: String?) -> String? {
        guard let text = text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}

/// 保留秒和小数秒两种 Instant 表达；展示用设备本地时区，解析失败时保留原文，不编造时间。
enum ChatTimestamp {
    static func date(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    /// 用日历的自然日判断今天／昨天，而不是减去 24 小时；夏令时切换也不会错一天。
    /// now 和 calendar 可由 XCTest 注入，测试不依赖运行机器的时间或时区。
    static func text(_ value: String, now: Date = Date(), expanded: Bool = false,
                     calendar: Calendar = .current) -> String {
        guard let date = date(value) else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // 年份与输出都使用公历和同一时区，用户选择佛历等系统日历时也不会显示非公历年份。
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        formatter.calendar = gregorian
        formatter.timeZone = calendar.timeZone
        if expanded {
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        } else if calendar.isDate(date, inSameDayAs: now) {
            formatter.dateFormat = "HH:mm"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            formatter.dateFormat = "'昨天 'HH:mm"
        } else if gregorian.component(.year, from: date) == gregorian.component(.year, from: now) {
            formatter.dateFormat = "MM-dd HH:mm"
        } else {
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
        }
        return formatter.string(from: date)
    }
}

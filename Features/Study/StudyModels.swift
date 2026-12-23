import Foundation

/// 字段逐项对应 study/StudyMapper.java 的 QueueRow。
/// wordId 是字符串，避免把后端的 64 位 ID 误当作可做算术的本地编号。
/// 遵守 `Codable` 与 `Sendable`，以便 O3 离线队列快照序列化落盘与后台线程安全传输。
struct StudyCard: Codable, Equatable, Identifiable, Sendable {
    let wordId: String
    let word: String
    let translation: String?
    let version: Int64
    let dueAt: String?
    let state: String

    var id: String { wordId }
}

/// 对应 ReviewService.Queue；正式学习不使用词本专用的 source / nextAfterId。
/// 日期保留后端原始字符串，今日额度以服务器的 localDate 和 timezone 为准。
struct StudyQueue: Codable, Equatable, Sendable {
    let items: [StudyCard]
    let localDate: String
    let timezone: String
    let newWordsUsed: Int
    let dailyNewLimit: Int
    let schedulingEnabled: Bool
}

/// 后端 StudyRequests.Rating 的大小写也是协议的一部分，不能直接发送中文按钮文案。
enum StudyRating: String, Codable, CaseIterable, Identifiable, Sendable {
    case again = "Again"
    case hard = "Hard"
    case good = "Good"
    case easy = "Easy"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .again: return "遗忘"
        case .hard: return "费力想起"
        case .good: return "正常回忆"
        case .easy: return "轻松回忆"
        }
    }

    /// 学习页使用原型规定的简短中文（重来/困难/良好/简单），
    /// 网络请求仍发送 rawValue（Again/Hard/Good/Easy），改按钮文案不会影响后端评分契约。
    var compactTitle: String {
        switch self {
        case .again: return "重来"
        case .hard: return "困难"
        case .good: return "良好"
        case .easy: return "简单"
        }
    }

    // Preview 的键来自 scheduling.Rating，使用全大写；POST 的 Rating 则使用上面的首字母大写。
    var previewKey: String { rawValue.uppercased() }
}

/// 正式评分只发送这三个字段，对应 StudyRequests.FormalReview。
/// 同一次提交（包括失败后的重试）保存完整请求及 UUID，不能在重试时改变评分或版本。
struct StudyReviewRequest: Encodable, Equatable, Sendable {
    let wordId: String
    let expectedVersion: Int64
    let rating: StudyRating
}

/// practice 只判断当前输入，不保存成绩；正文不能带 rating、版本或正式评分的幂等键。
struct StudySpellingPracticeRequest: Encodable, Equatable {
    let wordId: String
    let answer: String
}

/// correct 必须以服务端判定为准；normalizedAnswer 只用于协议解码，不能覆盖首次原始答案。
struct StudySpellingPracticeResult: Decodable {
    let wordId: String
    let correct: Bool
    let normalizedAnswer: String
}

/// 对应 StudyRequests.Spelling。answer 永远取首次输入，纠错框的内容不会进入此请求。
struct StudySpellingRequest: Encodable, Equatable {
    let wordId: String
    let expectedVersion: Int64
    let answer: String
    let rating: StudyRating
}

/// 将 ECDICT 的字面转义符转换为可读文本；不对输入答案做转换，以免改变用户首次作答。
enum StudyText {
    static func readable(_ value: String?) -> String? {
        guard let value = value else { return nil }
        let text = value
            .replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
            .replacingOccurrences(of: "\\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// 只解码界面需要的 Result 字段；不在客户端复制后端的排期算法或完整 CardSnapshot。
struct StudyReviewResult: Decodable {
    let wordId: String
    let version: Int64
    let dueAt: String
    let rating: StudyRating
    // 闪卡返回 null，拼写返回首次是否正确；正式成功响应也要校验它，防止误认其他成绩。
    let firstCorrect: Bool?
    let reviewedAt: String
    let localDate: String
    let timezone: String
    let newWordsUsed: Int
    let dailyNewLimit: Int
}

/// 上一词只保存最近一次已经确认的结果，供回看；它不重新加入队列，也不提供第二次评分入口。
struct StudyCompletedCard {
    let word: StudyWord
    let result: StudyReviewResult

    var intervalText: String {
        // 已保存结果用实际 dueAt / reviewedAt，当前未提交的卡仍使用 preview 中的预计间隔。
        StudyPreview.Schedule(due: result.dueAt, lastReview: result.reviewedAt).intervalText
    }
}

/// Preview.ratings 的值是 CardSnapshot；study 包的服务实际使用 due() 表示下一次到期时间。
/// 遵守 `Codable` 与 `Sendable`，供 O3 闪卡离线快照持久化与后台预拉安全写入。
struct StudyPreview: Codable, Equatable, Sendable {
    struct Schedule: Codable, Equatable, Sendable {
        let due: String
        let lastReview: String

        /// 与 Web StudyView.vue 一致：先四舍五入秒数，再按秒/分钟/小时/天的阈值选择单位。
        /// 使用两个服务端时间的差，手机时钟不准也不会改变评分间隔。
        var intervalText: String {
            guard let dueDate = Self.date(due), let reviewDate = Self.date(lastReview) else {
                return "正在读取…"
            }
            let seconds = max(0, dueDate.timeIntervalSince(reviewDate).rounded())
            if seconds < 60 { return "\(Int(seconds)) 秒后" }
            if seconds < 3_600 { return "\(Int((seconds / 60).rounded())) 分钟后" }
            if seconds < 86_400 { return "\(Int((seconds / 3_600).rounded())) 小时后" }
            return "\(Int((seconds / 86_400).rounded())) 天后"
        }

        private static func date(_ value: String) -> Date? {
            // Java Instant 可能有毫秒也可能没有；先试带小数秒的形式，再兼容整秒。
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: value)
        }
    }

    let wordId: String
    let version: Int64
    let ratings: [String: Schedule]

    func intervalText(for rating: StudyRating) -> String {
        ratings[rating.previewKey]?.intervalText ?? "正在读取…"
    }
}

/// 经允许补充核对 VocabularyMapper.WordView；仅声明闪卡实际展示的字段。
/// 后端无例句字段，因此不编造例句，也不把 definition 错当成例句。
struct StudyWord: Codable, Equatable, Sendable {
    let id: String
    let word: String
    let phonetic: String?
    let definition: String?
    let translation: String?
    let pos: String?
}

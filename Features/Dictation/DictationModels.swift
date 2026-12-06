import Foundation

/// 与后端 Attempt 一一对应。ID 和时间保留原始字符串，避免大整数及时间精度损失。
struct DictationAttempt: Decodable, Identifiable, Equatable {
    let id: String
    let contentVersion: Int
    let sentenceIndex: Int
    let answer: String
    let expectedText: String
    let correct: Bool
    let firstAttempt: Bool
    let diff: [DictationDiff]
    let createdAt: String

    var createdAtText: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractional = formatter.date(from: createdAt)
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = fractional ?? formatter.date(from: createdAt) else { return createdAt }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// type 使用原字符串，未来服务端新增差异类型时仍能展示两侧词语，不让整份成绩解码失败。
struct DictationDiff: Decodable, Equatable {
    let type: String
    let expected: String
    let actual: String

    var presentation: DictationDiffPresentation {
        switch type {
        case "MATCH": return DictationDiffPresentation(label: "一致", text: actual, isMatch: true)
        case "REPLACE": return DictationDiffPresentation(label: "替换", text: "\(actual) → \(expected)", isMatch: false)
        case "MISSING": return DictationDiffPresentation(label: "漏词", text: "应为 \(expected)", isMatch: false)
        case "EXTRA": return DictationDiffPresentation(label: "多词", text: "多写了 \(actual)", isMatch: false)
        default:
            return DictationDiffPresentation(label: "差异（\(type)）", text: "作答：\(actual)；原文：\(expected)", isMatch: false)
        }
    }
}

/// 这里只把服务端的差异转换成文案；不拆词、不比较两侧文字，也不计算正确率。
struct DictationDiffPresentation: Equatable {
    let label: String
    let text: String
    let isMatch: Bool
}

struct DictationSummary: Decodable, Equatable {
    let firstAttempts: Int
    let firstCorrect: Int
    let retries: Int
}

struct DictationRequest: Encodable, Equatable {
    let contentVersion: Int
    let sentenceIndex: Int
    let answer: String

    func validate() throws {
        guard (1...100).contains(contentVersion), (0...199).contains(sentenceIndex),
              DictationAnswer.isValid(answer) else {
            throw APIError.invalidRequest("听写参数无效：版本须为 1–100，句子索引须为 0–199，答案不能为空或超过 1000 个 UTF-16 单元。")
        }
    }
}

/// 一次逻辑提交固定正文和 UUID。UUID 的 36 个 ASCII 字符满足 [A-Za-z0-9_-]{1,64}。
/// 失败后重新发送同一个实例；开始新的练习才创建新实例，防止重试被重复记录。
struct DictationSubmission: Equatable {
    let body: DictationRequest
    let idempotencyKey: UUID

    init(contentVersion: Int, sentenceIndex: Int, answer: String, idempotencyKey: UUID = UUID()) {
        body = DictationRequest(contentVersion: contentVersion, sentenceIndex: sentenceIndex, answer: answer)
        self.idempotencyKey = idempotencyKey
    }
}

/// 字幕可能比实际媒体更长。只有裁剪后仍有声音的区间才允许作为单句播放目标。
struct DictationMediaRange: Equatable {
    let startMs: Int
    let endMs: Int

    init?(sentence: LessonSentence, durationMs: Int) {
        guard sentence.hasTiming, let start = sentence.startMs, let end = sentence.endMs,
              start < min(end, durationMs) else { return nil }
        startMs = start
        endMs = min(end, durationMs)
    }
}

enum DictationAnswer {
    static func isValid(_ answer: String) -> Bool {
        // Java String.length 和 Web .length 均按 UTF-16 计数；Swift Character 数不能用于这个上限。
        // trim 仅用于判断空白，实际提交保留原文；否则同键重放可能因为答案变化而发生冲突。
        !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && answer.utf16.count <= 1_000
    }
}

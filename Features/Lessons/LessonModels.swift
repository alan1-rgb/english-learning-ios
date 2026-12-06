import Foundation

/// ID 保留服务端字符串形式，避免把 Java long 转成浮点数后丢失精度。
struct LessonCourse: Decodable, Identifiable {
    let id: String
    let title: String
    let description: String
}

struct LessonSummary: Decodable, Identifiable {
    let id: String
    let courseId: String
    let title: String
    let currentVersion: Int
    let updatedAt: String

    var updatedAtText: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fractional = formatter.date(from: updatedAt)
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = fractional ?? formatter.date(from: updatedAt) else {
            // 后端 Instant 的序列化若有变化，显示原值，不凭空生成一个更新时间。
            return updatedAt
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct LessonSentence: Decodable {
    let text: String
    let translation: String
    let startMs: Int?
    let endMs: Int?

    /// 时间轴是可选数据；缺任一端或区间非法时，该句仍能阅读，但不能用于音频定位。
    var hasTiming: Bool {
        guard let start = startMs, let end = endMs else { return false }
        return start >= 0 && start < end && end <= LessonProgress.maximumPositionMs
    }
}

/// 只编码 SaveProgress 的四个字段；响应中的 updatedAt 不得回传，否则后端会拒绝未知字段。
struct LessonProgress: Codable, Equatable {
    static let maximumPositionMs = 86_400_000
    let contentVersion: Int
    let sentenceIndex: Int
    let positionMs: Int
    let completed: Bool
}

struct LessonDetail: Decodable, Identifiable {
    let id: String
    let courseId: String
    let title: String
    let version: Int
    let sentences: [LessonSentence]
    let progress: LessonProgress?

    var restoredProgress: LessonProgress {
        // 正文更新后索引可能已经指向另一句，必须连同播放位置和完成状态一起丢弃。
        guard let progress = progress, progress.contentVersion == version,
              sentences.indices.contains(progress.sentenceIndex),
              (0...LessonProgress.maximumPositionMs).contains(progress.positionMs) else {
            return LessonProgress(contentVersion: version, sentenceIndex: 0, positionMs: 0, completed: false)
        }
        return progress
    }
}

struct LessonMedia: Decodable {
    let id: String
    let lessonId: String
    let originalName: String
    let contentType: String
}

/// 使用半开区间 [startMs, endMs)：相邻句共享边界时，只高亮刚开始的下一句。
/// 服务端允许时间重叠和未排序；按正文顺序取第一个命中句，不排序或改写用户正文。
enum LessonTimeline {
    static func sentenceIndex(at positionMs: Int, sentences: [LessonSentence]) -> Int? {
        sentences.firstIndex { sentence in
            guard sentence.hasTiming, let start = sentence.startMs, let end = sentence.endMs else { return false }
            return start <= positionMs && positionMs < end
        }
    }

    static func timeText(milliseconds: Int) -> String {
        let seconds = max(0, milliseconds) / 1_000
        if seconds >= 3_600 {
            return String(format: "%d:%02d:%02d", seconds / 3_600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

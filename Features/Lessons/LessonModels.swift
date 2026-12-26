import Foundation

/// ID 保留服务端字符串形式，避免把 Java long 转成浮点数后丢失精度。
/// 遵循 `Hashable`（基于全部值属性自动合成）以支持作为 `LessonsRoute` 值类型导航路由的关联值，不改变任何展示与比较行为。
struct LessonCourse: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let description: String
    let lessonCount: Int
    let completedCount: Int

    /// 空课程不能算完成；也不能使用 >=，否则异常的超额计数会被误认成已完成。
    var isCompleted: Bool { lessonCount > 0 && completedCount == lessonCount }

    init(id: String, title: String, description: String, lessonCount: Int = 0, completedCount: Int = 0) {
        self.id = id
        self.title = title
        self.description = description
        self.lessonCount = lessonCount
        self.completedCount = completedCount
    }

    private enum CodingKeys: String, CodingKey { case id, title, description, lessonCount, completedCount }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        description = try values.decode(String.self, forKey: .description)
        // 兼容旧响应或 null：未知计数按 0 显示，绝不拿本机历史猜测服务端完成数。
        lessonCount = try values.decodeIfPresent(Int.self, forKey: .lessonCount) ?? 0
        completedCount = try values.decodeIfPresent(Int.self, forKey: .completedCount) ?? 0
    }
}

struct LessonSummary: Decodable, Identifiable {
    let id: String
    let courseId: String
    let title: String
    let currentVersion: Int
    let updatedAt: String
    let completed: Bool

    init(id: String, courseId: String, title: String, currentVersion: Int, updatedAt: String,
         completed: Bool = false) {
        self.id = id
        self.courseId = courseId
        self.title = title
        self.currentVersion = currentVersion
        self.updatedAt = updatedAt
        self.completed = completed
    }

    private enum CodingKeys: String, CodingKey { case id, courseId, title, currentVersion, updatedAt, completed }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        courseId = try values.decode(String.self, forKey: .courseId)
        title = try values.decode(String.self, forKey: .title)
        currentVersion = try values.decode(Int.self, forKey: .currentVersion)
        updatedAt = try values.decode(String.self, forKey: .updatedAt)
        // 旧服务器缺少此字段时保守地显示未完成；新版正文是否完成由服务器负责判断。
        completed = try values.decodeIfPresent(Bool.self, forKey: .completed) ?? false
    }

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

/// 单条课文句子与时间轴模型；支持 `Codable` 以便 O2 离线正文写穿与本地无损还原。
struct LessonSentence: Codable, Equatable {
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

    /// 完成状态按正文版本和布尔值确认。网络往返期间播放可能已经前进，不能等位置也相等。
    func confirms(_ target: LessonProgress) -> Bool {
        contentVersion == target.contentVersion && completed == target.completed
    }
}

/// 课文正文详情快照；遵循 `Codable` 供 O2 经由 `OfflineCacheStore.saveLesson` / `loadLesson` 持久化。
struct LessonDetail: Codable, Identifiable {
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

/// 课文原音频元数据；兼容服务端的可选 `sizeBytes`（字节数）与 `sha256`（摘要）字段，用于缓存完整性核验。
struct LessonMedia: Codable, Equatable {
    let id: String
    let lessonId: String
    let originalName: String
    let contentType: String
    /// 服务端声明的音频总字节数；旧接口或测试夹具省略时为 `nil`，不影响解码。
    let sizeBytes: Int64?
    /// 服务端返回的音频文件 SHA-256 摘要（预留完整性校验）；未返回时为 `nil`。
    let sha256: String?

    init(
        id: String,
        lessonId: String,
        originalName: String,
        contentType: String,
        sizeBytes: Int64? = nil,
        sha256: String? = nil
    ) {
        self.id = id
        self.lessonId = lessonId
        self.originalName = originalName
        self.contentType = contentType
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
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

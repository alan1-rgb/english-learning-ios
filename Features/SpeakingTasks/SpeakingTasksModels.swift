import Foundation

/// 列表接口直接返回完整任务；详情使用这份场景、目标和句型，不猜测不存在的详情接口。
/// ID 原样保留为字符串，模板版本用于提交时确认用户练习的是哪一版内容。
struct SpeakingTask: Decodable, Identifiable {
    let id: String
    let version: Int
    let category: String
    let title: String
    let scenario: String
    let goal: String
    let patterns: [String]
}

/// 完成记录中的标题和句型是服务端保存的历史快照，不能用当前任务内容覆盖。
/// selfRating 是用户本人填写的自评，始终保留原始 1…5 数值，不转换为机器分数或等级。
struct SpeakingTaskCompletion: Decodable, Identifiable {
    let id: String
    let taskId: String
    let templateVersion: Int
    let title: String
    let targetPatterns: String?
    let selfRating: Int
    let reflection: String?
    let createdAt: String

    var reflectionText: String {
        guard let reflection = reflection, !reflection.isEmpty else {
            return "未填写复盘笔记"
        }
        return reflection
    }

    /// 服务端 Instant 可能带小数秒；转成实际时刻后排序，避免时区写法影响顺序。
    /// 无法识别的时间保留原文供展示，排在有效时间之后，不让一条坏时间挡住全部历史。
    var date: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: createdAt) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: createdAt)
    }
}

struct SpeakingTaskCompletionRequest: Encodable, Equatable {
    let templateVersion: Int
    let selfRating: Int
    let reflection: String

    /// Web 的字符串长度和 Java 的 @Size 都按 UTF-16 计数；emoji 可能占两个单位。
    /// 允许空笔记，提交原文；不 trim、不截断，避免默默改变用户的复盘内容。
    var isValid: Bool { (1...5).contains(selfRating) && reflection.utf16.count <= 2_000 }
}

struct SpeakingTaskRow: Identifiable {
    let task: SpeakingTask
    let completionCount: Int
    let latestCompletion: SpeakingTaskCompletion?
    let historyLoaded: Bool
    var id: String { task.id }

    var completionText: String {
        historyLoaded ? "已完成 \(completionCount) 次" : "完成次数待加载"
    }

    var ratingText: String {
        if let latest = latestCompletion { return "最近自评：\(latest.selfRating)/5" }
        return historyLoaded ? "尚未自评" : "最近自评待加载"
    }
}

struct SpeakingTaskCategory: Identifiable {
    let name: String
    var tasks: [SpeakingTaskRow]
    var id: String { name }

    /// 以任务 ID 关联历史，不能按标题关联；不同任务可以同名，旧记录也可能保存旧标题。
    /// 类别与类别内条目保留列表的首次出现顺序，先按记录 ID 去重，幂等重放不会增加次数。
    static func group(tasks: [SpeakingTask], completions: [SpeakingTaskCompletion],
                      historyLoaded: Bool) -> [SpeakingTaskCategory] {
        let history = Dictionary(grouping: SpeakingTaskHistory.sorted(completions), by: \.taskId)
        var groups: [SpeakingTaskCategory] = []
        for task in tasks {
            let records = history[task.id] ?? []
            let row = SpeakingTaskRow(task: task, completionCount: records.count,
                                      latestCompletion: records.first, historyLoaded: historyLoaded)
            if let index = groups.firstIndex(where: { $0.name == task.category }) {
                groups[index].tasks.append(row)
            } else {
                groups.append(SpeakingTaskCategory(name: task.category, tasks: [row]))
            }
        }
        return groups
    }
}

enum SpeakingTaskHistory {
    /// 不截断历史，否则列表完成次数会偏小。相同时刻用十进制记录 ID 倒序稳定排列。
    /// 首次出现的记录优先，调用方把刚收到的 POST 回执放前面即可防止旧 GET 覆盖它。
    static func sorted(_ completions: [SpeakingTaskCompletion]) -> [SpeakingTaskCompletion] {
        var seen = Set<String>()
        let dated = completions.filter { seen.insert($0.id).inserted }.map { ($0, $0.date) }
        return dated.sorted { lhs, rhs in
            let left = lhs.1 ?? .distantPast
            let right = rhs.1 ?? .distantPast
            if left != right { return left > right }
            if lhs.0.id.count != rhs.0.id.count { return lhs.0.id.count > rhs.0.id.count }
            return lhs.0.id > rhs.0.id
        }.map { $0.0 }
    }
}

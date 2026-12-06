import Foundation

/// 后端把 ID 编码为字符串，原样保存可以避免大整数转浮点数后丢失精度。
struct GrammarPointSummary: Decodable, Identifiable {
    let id: String
    let category: String
    let title: String
}

struct GrammarPoint: Decodable, Identifiable {
    let id: String
    let category: String
    let title: String
    let explanation: String?
    let examples: [GrammarExample]
    let commonMistakes: String?
    var exercises: [GrammarExercise]
}

struct GrammarExample: Decodable {
    let text: String
    let translation: String?
}

/// 题目 DTO 故意没有答案字段；评分和首答归属只能使用服务端返回的 Attempt。
struct GrammarExercise: Decodable, Identifiable {
    let id: String
    let type: String
    let prompt: String
    let options: [String]
    let version: Int
    var history: [GrammarAttempt]

    var typeTitle: String {
        switch type {
        case "CHOICE": return "选择"
        case "FILL": return "填空"
        case "ORDER": return "排序"
        case "CORRECT": return "改错"
        default: return type
        }
    }
}

struct GrammarAttempt: Decodable, Identifiable {
    let id: String
    let exerciseId: String
    let exerciseVersion: Int
    let answer: String
    let correct: Bool
    let firstAttempt: Bool
    let expectedAnswer: String?
    let explanation: String?
    let createdAt: String

    var resultText: String { correct ? "正确" : "错误" }
    var attemptText: String { firstAttempt ? "首答" : "重试" }

    /// Instant 可带小数秒。按实际时刻排序，不能直接比较带不同时区的原始字符串。
    var date: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: createdAt) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: createdAt)
    }
}

/// 汇总包含所有历史版本；分母为零代表没有记录，不能把它显示为 0% 的错误成绩。
struct GrammarSummary: Decodable {
    let pointId: String
    let category: String
    let title: String
    let firstAttempts: Int64
    let firstCorrect: Int64
    let retries: Int64
    let retryCorrect: Int64

    var firstRateText: String { Self.rate(correct: firstCorrect, total: firstAttempts) }
    var retryRateText: String { Self.rate(correct: retryCorrect, total: retries) }

    private static func rate(correct: Int64, total: Int64) -> String {
        guard total > 0 else { return "未作答" }
        let percent = Int((Double(correct) / Double(total) * 100).rounded())
        return "\(correct)/\(total)（\(percent)%）"
    }
}

struct GrammarPointRow: Identifiable {
    let point: GrammarPointSummary
    let summary: GrammarSummary?
    var id: String { point.id }
    // 缺少汇总与服务端明确返回零是两种情况，不能把网络失败伪装成未作答。
    var firstRateText: String { summary?.firstRateText ?? "暂无统计" }
    var retryRateText: String { summary?.retryRateText ?? "暂无统计" }
}

struct GrammarCategory: Identifiable {
    let name: String
    var points: [GrammarPointRow]
    var id: String { name }

    /// 类别和类别内条目均保留服务端首次出现的顺序，汇总只通过 pointId 合并。
    static func group(points: [GrammarPointSummary], summaries: [GrammarSummary]) -> [GrammarCategory] {
        var byID: [String: GrammarSummary] = [:]
        for summary in summaries { byID[summary.pointId] = summary }
        var groups: [GrammarCategory] = []
        for point in points {
            let row = GrammarPointRow(point: point, summary: byID[point.id])
            if let index = groups.firstIndex(where: { $0.name == point.category }) {
                groups[index].points.append(row)
            } else {
                groups.append(GrammarCategory(name: point.category, points: [row]))
            }
        }
        return groups
    }
}

enum GrammarHistory {
    /// 幂等重放可能返回已有 ID：先去重、再按时间倒序、最后保留每题最近 20 条。
    /// 同时刻以十进制 ID 倒序稳定排列；保留各版本的服务端 firstAttempt，绝不自行重算。
    static func recent(_ attempts: [GrammarAttempt]) -> [GrammarAttempt] {
        var seen = Set<String>()
        let dated = attempts.filter { seen.insert($0.id).inserted }.map { ($0, $0.date) }
        return Array(dated.sorted { lhs, rhs in
            let left = lhs.1 ?? .distantPast
            let right = rhs.1 ?? .distantPast
            if left != right { return left > right }
            if lhs.0.id.count != rhs.0.id.count { return lhs.0.id.count > rhs.0.id.count }
            return lhs.0.id > rhs.0.id
        }.prefix(20).map { $0.0 })
    }
}

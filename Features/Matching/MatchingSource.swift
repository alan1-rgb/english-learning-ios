import Foundation

/// rawValue 是接口使用的固定参数，中文标题只负责显示，不能把中文标题作为 source 发送。
enum MatchingSource: String, CaseIterable, Identifiable {
    case today
    case favorite
    case mistaken
    case book

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: return "今日词汇"
        case .favorite: return "收藏词汇"
        case .mistaken: return "错词"
        case .book: return "指定词书"
        }
    }
}

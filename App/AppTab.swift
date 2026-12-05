import SwiftUI

/// 用枚举统一管理五个固定入口；显示标题和 SF Symbols 名称都从这里读取。
/// Settings 只是独立的占位视图，本阶段不增加第六个 Tab 或设置跳转。
enum AppTab: String, CaseIterable, Identifiable {
    case home
    case study
    case lessons
    case chat
    case dictionary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return "首页"
        case .study: return "学习"
        case .lessons: return "课文"
        case .chat: return "对话"
        case .dictionary: return "词典"
        }
    }

    // 只使用 iOS 16 已提供的系统符号，避免引入外部图标资源或更高版本 API。
    var symbol: String {
        switch self {
        case .home: return "house"
        case .study: return "square.grid.2x2"
        case .lessons: return "book"
        case .chat: return "bubble.left.and.bubble.right"
        case .dictionary: return "character.book.closed"
        }
    }

    @ViewBuilder
    var page: some View {
        switch self {
        case .home: HomeView()
        case .study: StudyView()
        case .lessons: LessonsView()
        case .chat: ChatView()
        case .dictionary: DictionaryView()
        }
    }
}

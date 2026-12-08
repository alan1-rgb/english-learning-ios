import Foundation
import Combine

/// hub 是首页中的两张导航卡，不增加底部 Tab；顺序同时决定页面显示和路由测试的遍历顺序。
enum LearningHub: String, CaseIterable, Identifiable {
    case practice
    case words

    var id: String { rawValue }
    var title: String { self == .practice ? "练习" : "单词" }
    var subtitle: String {
        self == .practice ? "阅读、听力、语法与口语" : "今日计划、闪卡与词汇工具"
    }
    var symbol: String { self == .practice ? "square.grid.2x2" : "character.book.closed" }
    var routes: [HubRoute] {
        switch self {
        case .practice: return [.reading, .listening, .grammar, .speaking, .lessons, .chat, .matching, .history]
        case .words: return [.flashcards, .dueReview, .wordbook, .notebook, .dictionary, .matching]
        }
    }
}

/// 把入口与实际目的页分开：阅读、听力和选择课文都使用已有课程目录，不能伪造课文 ID。
/// 学习历史保留单独目的地，未来页面合入时只需替换该目的地的视图，不改变入口标识。
enum HubDestination: Equatable {
    case lessons, grammar, speaking, chat, matching, history
    case study(StudyModel.Scope)
    case wordbook, notebook, dictionary

    var providesNavigationStack: Bool {
        switch self {
        case .lessons, .chat, .study: return true
        default: return false
        }
    }
}

enum HubRoute: String, CaseIterable, Identifiable {
    case reading, listening, grammar, speaking, lessons, chat, matching, history
    case flashcards, dueReview, wordbook, notebook, dictionary

    var id: String { rawValue }

    var destination: HubDestination {
        switch self {
        case .reading, .listening, .lessons: return .lessons
        case .grammar: return .grammar
        case .speaking: return .speaking
        case .chat: return .chat
        case .matching: return .matching
        case .history: return .history
        case .flashcards: return .study(.all)
        case .dueReview: return .study(.due)
        case .wordbook: return .wordbook
        case .notebook: return .notebook
        case .dictionary: return .dictionary
        }
    }

    var title: String {
        switch self {
        case .reading: return "阅读"
        case .listening: return "听力"
        case .grammar: return "语法"
        case .speaking: return "口语"
        case .lessons: return "选择课文"
        case .chat: return "AI 聊天"
        case .matching: return "词汇配对"
        case .history: return "学习历史"
        case .flashcards: return "闪卡"
        case .dueReview: return "到期复习"
        case .wordbook: return "词书"
        // 与学习页、学习历史及“我的”统一名称，让用户明确这些入口打开的是同一份生词本。
        case .notebook: return "生词本"
        case .dictionary: return "查词（词典）"
        }
    }

    var subtitle: String {
        switch self {
        case .reading: return "选择课文，阅读正文与讲解"
        case .listening: return "选择课文，使用音频、盲听与听写"
        case .grammar: return "浏览语法知识与练习"
        case .speaking: return "进入口语任务与自评"
        case .lessons: return "浏览课程，查找要学的课文"
        case .chat: return "继续会话或开始新对话"
        case .matching: return "用配对练习巩固词义"
        case .history: return "学习记录入口，敬请期待"
        case .flashcards: return "继续今日单词学习"
        case .dueReview: return "巩固已到复习时间的单词"
        case .wordbook: return "浏览词书与收藏"
        case .notebook: return "整理生词与自由练习"
        case .dictionary: return "搜索单词、释义与发音"
        }
    }

    var symbol: String {
        switch self {
        case .reading: return "book"
        case .listening: return "headphones"
        case .grammar: return "text.book.closed"
        case .speaking: return "bubble.left.and.bubble.right"
        case .lessons: return "books.vertical"
        case .chat: return "bubble.left.and.text.bubble.right"
        case .matching: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        case .flashcards: return "rectangle.on.rectangle"
        case .dueReview: return "clock"
        case .wordbook: return "books.vertical"
        case .notebook: return "book.closed"
        case .dictionary: return "magnifyingglass"
        }
    }
}

/// SwiftUI 的弹层绑定与 XCTest 共用这个路由状态；关闭弹层只清路由，不重置业务模型。
@MainActor
final class HubNavigation: ObservableObject {
    @Published var presentedRoute: HubRoute?
    @Published private(set) var studyNotice: String?

    func open(_ route: HubRoute, study: StudyModel) {
        studyNotice = nil
        if case .study(let scope) = route.destination {
            // 沿用 StudyModel 的互斥保护：待确认评级、已作答拼写或请求进行中时，入口不能强行换队列。
            // 先尝试切为闪卡，再选范围；如果模型拒绝切换，仍可进入原练习完成或重试，且明确告知用户。
            study.changeMode(.flashcard)
            study.open(scope: scope)
            if study.scope != scope || study.mode != .flashcard {
                studyNotice = "当前练习暂时不能切换，已为你保留原进度。请先完成或重试当前练习，再选择学习范围。"
            }
        }
        presentedRoute = route
    }

    func dismiss() {
        presentedRoute = nil
        studyNotice = nil
    }
}

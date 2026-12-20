import Foundation
import Combine

/// 两个中心的入口位置不同。练习中心由首页的「全部」打开，单词中心从学习范围菜单进入。
enum LearningHub: String, CaseIterable, Identifiable {
    case practice
    case words

    var id: String { rawValue }
    var title: String { self == .practice ? "练习中心" : "单词中心" }
    var routes: [HubRoute] {
        switch self {
        case .practice: return HubRoute.quickEntries + HubRoute.practiceEntries
        case .words: return [.flashcards, .dueReview, .wordbook, .notebook, .dictionary, .matching]
        }
    }
}

/// 阅读和听力使用同一篇课文，只有进入时的盲听模式不同。没有阅读历史时仍可选择课文。
enum HubDestination: Equatable {
    case lessons, grammar, speaking, chat, matching, history
    case reader(blind: Bool), dictation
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
    case reading, listening, speaking, grammar, dictation, matching, chat, history, lessons

    // 两个网格都按这个数组从左到右、从上到下排列，避免出现相同图标指向不同页面。
    static let quickEntries: [HubRoute] = [.reading, .listening, .speaking, .grammar]
    static let practiceEntries: [HubRoute] = [.dictation, .matching, .chat, .history]
    case flashcards, dueReview, wordbook, notebook, dictionary

    var id: String { rawValue }

    var destination: HubDestination {
        switch self {
        case .reading: return .reader(blind: false)
        case .listening: return .reader(blind: true)
        case .dictation: return .dictation
        case .lessons: return .lessons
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
        case .dictation: return "逐句听写"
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
        case .reading, .listening, .speaking, .grammar, .history: return ""
        case .dictation: return "根据课文音频还原原句"
        case .lessons: return "浏览课程，查找要学的课文"
        case .chat: return "用英语练习日常对话"
        case .matching: return "匹配单词与中文释义"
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
        case .grammar, .dictation: return "pencil"
        case .speaking: return "mic"
        case .lessons: return "books.vertical"
        case .chat: return "bubble.left.and.text.bubble.right"
        case .matching: return "square.grid.2x2"
        case .history: return "clock"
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

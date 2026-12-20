import Foundation
import Combine

/// 单词中心等聚合页的分组结构，用来把相关入口放进同一张圆角卡片内。
/// 例如“学习方式”和“词汇工具”各是一组，界面展示与单元测试都共用这一份分组定义。
struct HubSection: Identifiable, Equatable {
    let id: String
    let title: String
    let routes: [HubRoute]
}

/// 两个中心的入口位置不同：练习中心由首页的「全部」打开，单词中心由学习页快捷入口/菜单/工具弹层进入。
/// 顺序同时决定页面显示和路由测试的遍历顺序。
enum LearningHub: String, CaseIterable, Identifiable {
    case practice
    case words

    var id: String { rawValue }
    /// 练习中心（P1）与单词中心（P2）分别使用与原型一致的页面标题。
    var title: String { self == .practice ? "练习中心" : "单词中心" }
    var subtitle: String {
        self == .practice ? "阅读、听力、语法与口语" : "今日学习、复习与词汇工具"
    }
    var symbol: String { self == .practice ? "square.grid.2x2" : "character.book.closed" }

    /// 单词中心按 P2 原型分为“学习方式”和“词汇工具”两组；
    /// 顶部的“今日学习”主卡片负责触发 `.flashcards`，所以它不重复出现在下方分组列表里。
    var sections: [HubSection] {
        switch self {
        case .practice:
            return [HubSection(id: "practice.all", title: "练习项目", routes: routes)]
        case .words:
            return [
                HubSection(id: "words.study", title: "学习方式", routes: [.dueReview, .spelling, .matching]),
                HubSection(id: "words.tools", title: "词汇工具", routes: [.dictionary, .notebook, .wordbook])
            ]
        }
    }

    var routes: [HubRoute] {
        switch self {
        // 练习中心按 P1 原型由“专项练习（4项）+ 更多练习（4项）”组成，不含旧的选择课文入口。
        case .practice: return HubRoute.quickEntries + HubRoute.practiceEntries
        // 单词中心按 P2 原型保留 flashcards（由今日学习主卡片触发），并按顺序补齐拼写练习入口。
        case .words: return [.flashcards, .dueReview, .spelling, .matching, .dictionary, .notebook, .wordbook]
        }
    }
}

/// 阅读和听力使用同一篇课文，只有进入时的盲听模式不同。没有阅读历史时仍可选择课文。
enum HubDestination: Equatable {
    case lessons, grammar, speaking, chat, matching, history
    // P1 新增：阅读/听力共用课文阅读器（通过 blind 区分），听写进入独立逐句听写页。
    case reader(blind: Bool), dictation
    /// P2 扩展：同时记录学习范围（今日学习/到期复习）和学习模式（闪卡/拼写），避免拼写入口打开后停留在闪卡。
    case study(StudyModel.Scope, StudyModel.Mode)
    case wordbook, notebook, dictionary

    var providesNavigationStack: Bool {
        switch self {
        case .lessons, .chat, .study: return true
        default: return false
        }
    }
}

enum HubRoute: String, CaseIterable, Identifiable {
    // 保留 P1 专项与更多练习路由，以及 P2 单词中心新增的 spelling 路由。
    case reading, listening, speaking, grammar, dictation, matching, chat, history, lessons
    case flashcards, dueReview, spelling, wordbook, notebook, dictionary

    // 两个网格都按这个数组从左到右、从上到下排列，避免出现相同图标指向不同页面。
    static let quickEntries: [HubRoute] = [.reading, .listening, .speaking, .grammar]
    static let practiceEntries: [HubRoute] = [.dictation, .matching, .chat, .history]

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
        case .flashcards: return .study(.all, .flashcard)
        case .dueReview: return .study(.due, .flashcard)
        case .spelling: return .study(.all, .spelling)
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
        case .spelling: return "拼写练习"
        case .wordbook: return "词书管理"
        // 与学习页、学习历史及“我的”统一名称，让用户明确这些入口打开的是同一份生词本。
        case .notebook: return "生词本"
        case .dictionary: return "查词"
        }
    }

    var subtitle: String {
        switch self {
        case .reading, .listening, .speaking, .grammar, .history: return ""
        case .dictation: return "根据课文音频还原原句"
        case .lessons: return "浏览课程，查找要学的课文"
        // P1 练习中心与 P2 单词中心共用入口文案：history 已在第 121 行留空保持列表紧凑，避免与上面分支重复匹配。
        case .chat: return "用英语练习日常对话"
        case .matching: return "匹配单词与中文释义"
        case .flashcards: return "继续今日单词学习"
        case .dueReview: return "巩固已到复习时间的单词"
        case .spelling: return "看释义拼写单词，检验记忆"
        case .wordbook: return "选择词书、导入与词库管理"
        case .notebook: return "生词、错词与已掌握单词"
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
        case .spelling: return "keyboard"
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
        if case .study(let scope, let mode) = route.destination {
            // 沿用 StudyModel 的互斥保护：待确认评级、已作答拼写或请求进行中时，入口不能强行换队列。
            // 先按目标入口尝试切换学习模式（闪卡或拼写），再切换学习范围；
            // 如果模型因未完成当前题而拒绝切换，仍打开原练习让用户完成或重试，并给出明确提示。
            study.changeMode(mode)
            study.open(scope: scope)
            if study.scope != scope || study.mode != mode {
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

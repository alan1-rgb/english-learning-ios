import Foundation

/// 学习历史页顶部的四段筛选选项：对应原型“全部 / 课文 / 单词 / 对话”。
/// 定义为独立枚举，方便视图与单元测试共享同一套筛选判定逻辑。
enum LearningHistoryFilter: String, CaseIterable, Identifiable {
    case all
    case lessons
    case words
    case chat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .lessons: return "课文"
        case .words: return "单词"
        case .chat: return "对话"
        }
    }
}

/// 把存储快照转换成页面需要的文字和跳转参数；不请求网络，也不复制一份可变历史。
/// 视图每次收到仓库更新都会重新组装，因此重开课文、退出和切换账号后不会保留旧列表。
struct LearningHistoryPresentation {
    struct Row: Identifiable {
        let entry: LessonHistoryEntry
        var id: String { entry.id }
        var title: String { entry.title }
        var courseId: String { entry.courseId }

        var statusText: String {
            switch entry.status {
            case .completed: return "已完成"
            case .learning: return "学习中"
            // 没有服务端进度或进度版本过期时，打开过不等于已经开始学习。
            case nil: return "仅打开过，无进度快照"
            }
        }
    }

    let rows: [Row]

    init(entries: [LessonHistoryEntry]) {
        // 仓库已经负责去重、最近在前和最多 100 条；页面保留其顺序与全部条目。
        rows = entries.map { Row(entry: $0) }
    }

    var emptyMessage: String? {
        rows.isEmpty ? "本机还没有打开记录。打开课文后，会在这里留下继续学习的入口。" : nil
    }

    /// 当前筛选态是否需要展示本机课文记录。
    func showsLessons(for filter: LearningHistoryFilter) -> Bool {
        filter == .all || filter == .lessons
    }

    /// 当前筛选态是否需要展示单词相关记录与入口（单词学习、生词本、学习统计）。
    func showsWords(for filter: LearningHistoryFilter) -> Bool {
        filter == .all || filter == .words
    }

    /// 当前筛选态是否需要展示对话记录入口（返回 AI 聊天）。
    func showsChat(for filter: LearningHistoryFilter) -> Bool {
        filter == .all || filter == .chat
    }

    /// 只有筛选态包含课文且本机尚无课文记录时，才显示“无课文打开记录”空态引导。
    func showsLessonEmptyState(for filter: LearningHistoryFilter) -> Bool {
        showsLessons(for: filter) && rows.isEmpty
    }
}

import Foundation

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
}

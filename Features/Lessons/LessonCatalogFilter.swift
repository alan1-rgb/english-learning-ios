import Foundation

/// “打开过”只查看本机历史；“已完成”使用目录接口给出的当前用户状态，两者互不替代。
enum LessonRecordFilter: String, CaseIterable, Identifiable {
    case all, opened, completed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .opened: return "本机打开过"
        case .completed: return "已完成"
        }
    }

    func matches(opened: Bool, completed: Bool) -> Bool {
        switch self {
        case .all: return true
        case .opened: return opened
        case .completed: return completed
        }
    }
}

/// 搜索与记录条件取交集；课程名命中时保留该课程下符合记录条件的所有课文。
enum LessonCatalogFilter {
    static func lessons(_ lessons: [LessonSummary], courseTitle: String, query: String,
                        filter: LessonRecordFilter, history: [LessonHistoryEntry]) -> [LessonSummary] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return lessons.filter { lesson in
            let opened = history.contains { $0.id == lesson.id && $0.courseId == lesson.courseId }
            // 历史即使显示旧版本已完成，也不能覆盖本次服务器返回的 completed。
            return filter.matches(opened: opened, completed: lesson.completed) && (query.isEmpty
                || courseTitle.localizedCaseInsensitiveContains(query)
                || lesson.title.localizedCaseInsensitiveContains(query))
        }
    }

    static func courses(_ courses: [LessonCourse], query: String,
                        filter: LessonRecordFilter, history: [LessonHistoryEntry]) -> [LessonCourse] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return courses.filter { course in
            let opened = history.contains { $0.courseId == course.id }
            return filter.matches(opened: opened, completed: course.isCompleted)
                && (query.isEmpty || course.title.localizedCaseInsensitiveContains(query))
        }
    }
}

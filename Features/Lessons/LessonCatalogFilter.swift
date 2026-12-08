import Foundation

/// 筛选仅依据此设备保存的历史快照；“已完成”不代表刚刚向服务器重新核验过。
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

    func matches(_ entry: LessonHistoryEntry?) -> Bool {
        switch self {
        case .all: return true
        case .opened: return entry != nil
        case .completed: return entry?.status == .completed
        }
    }
}

/// 搜索与记录条件取交集；课程名命中时保留该课程下符合记录条件的所有课文。
enum LessonCatalogFilter {
    static func lessons(_ lessons: [LessonSummary], courseTitle: String, query: String,
                        filter: LessonRecordFilter, history: [LessonHistoryEntry]) -> [LessonSummary] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return lessons.filter { lesson in
            let entry = history.first { $0.id == lesson.id && $0.courseId == lesson.courseId }
            // 正文版本更新后，旧版的完成快照不能让新版课文出现在“已完成”中；打开记录仍有效。
            let matchesVersion = filter != .completed || entry?.version == lesson.currentVersion
            return filter.matches(entry) && matchesVersion && (query.isEmpty
                || courseTitle.localizedCaseInsensitiveContains(query)
                || lesson.title.localizedCaseInsensitiveContains(query))
        }
    }

    static func courses(_ courses: [LessonCourse], query: String,
                        filter: LessonRecordFilter, history: [LessonHistoryEntry]) -> [LessonCourse] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return courses.filter { course in
            let matchesRecord = filter == .all || history.contains {
                $0.courseId == course.id && filter.matches($0)
            }
            return matchesRecord && (query.isEmpty || course.title.localizedCaseInsensitiveContains(query))
        }
    }
}

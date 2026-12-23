import Combine
import Foundation

/// 运输控件只使用课程目录的真实顺序，不通过课文 ID 加减猜测相邻课文。
/// 目录可能超过一页；全部读完后才开放切课，避免在分页边界把“下一课”误判为不存在。
@MainActor
final class LessonNavigationModel: ObservableObject {
    @Published private(set) var lessonId: String
    @Published private(set) var lessons: [LessonSummary] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private let courseId: String
    private let service: LessonsService
    private var hasLoaded = false

    init(lessonId: String, courseId: String, service: LessonsService) {
        self.lessonId = lessonId
        self.courseId = courseId
        self.service = service
    }

    var previous: LessonSummary? { neighbor(offset: -1) }
    var next: LessonSummary? { neighbor(offset: 1) }

    private func neighbor(offset: Int) -> LessonSummary? {
        guard hasLoaded, let index = lessons.firstIndex(where: { $0.id == lessonId }),
              lessons.indices.contains(index + offset) else { return nil }
        return lessons[index + offset]
    }

    func select(_ id: String) {
        // 切课只接受已确认的相邻目标；按钮连点也不能跳到别的课程或不存在的课文。
        guard id == previous?.id || id == next?.id else { return }
        lessonId = id
    }

    func load() async {
        guard !isLoading, !hasLoaded else { return }
        // 若课程列表页刚刚完整加载过本课程全部目录，直接命中内存快照，避免进详情页重复请求。
        if let cached = service.cachedCourseDirectory(courseId: courseId) {
            lessons = cached
            errorMessage = nil
            hasLoaded = true
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            var loaded: [LessonSummary] = []
            var cursor: String?
            var seenCursors = Set<String>()
            repeat {
                let page = try await service.lessons(courseId: courseId, afterId: cursor)
                try Task.checkCancellation()
                guard page.items.allSatisfy({ $0.courseId == courseId }) else { throw APIError.invalidResponse }
                loaded.append(contentsOf: page.items)
                cursor = page.nextAfterId
                // 防止异常接口反复返回同一游标，让常驻控件无限请求目录。
                if let cursor = cursor, !seenCursors.insert(cursor).inserted { throw APIError.invalidResponse }
            } while cursor != nil
            // 与目录列表一致：相邻分页可能重叠，保留第一次出现的位置，不重排后续课文。
            var seenIDs = Set<String>()
            lessons = loaded.filter { seenIDs.insert($0.id).inserted }
            service.cacheCompleteCourseDirectory(courseId: courseId, lessons: lessons)
            hasLoaded = true
        } catch is CancellationError {
            // 离页取消不显示错误；下次进入仍可重新加载目录。
        } catch {
            errorMessage = "课程目录加载失败，暂时无法切换课文。"
        }
    }
}

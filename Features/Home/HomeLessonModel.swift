import Combine
import Foundation

/// 首页只展示最近课文的服务器快照，不创建阅读器，也不把预览当成一次打开记录。
@MainActor
final class HomeLessonModel: ObservableObject {
    @Published private(set) var detail: LessonDetail?
    @Published private(set) var courseTitle: String?
    @Published private(set) var lessonNumber: Int?
    @Published private(set) var errorMessage: String?

    private let service: LessonsService
    // 每次刷新都有独立代次：同账号快速离开再回来时，旧请求不能覆盖新请求的结果。
    private var generation = UUID()
    private var refreshTask: Task<Void, Never>?

    init(service: LessonsService) { self.service = service }

    /// 句子索引从 0 开始，例如第 3 句的索引是 2；不能加 1 后冒充已读句数。
    /// restoredProgress 已处理旧正文版本、越界索引和非法播放位置，首页沿用同一恢复规则。
    var percent: Int? {
        guard let detail = detail else { return nil }
        let progress = detail.restoredProgress
        if progress.completed { return 100 }
        guard !detail.sentences.isEmpty else { return 0 }
        return Int((Double(progress.sentenceIndex) / Double(detail.sentences.count) * 100).rounded())
    }

    /// courses 应传首页已经加载的完整列表，而不是用于展示的前三项。
    /// 默认空数组兼容独立调用；找不到目标时使用服务端游标查找，不能根据课程 ID 猜分页。
    func refresh(_ entry: LessonHistoryEntry?, courses: [LessonCourse] = []) async {
        // 已取消的旧页面任务不应清空新页面的数据，也不能取消新页面正在进行的请求。
        guard !Task.isCancelled else { return }
        refreshTask?.cancel()
        let current = UUID()
        generation = current
        detail = nil
        courseTitle = nil
        lessonNumber = nil
        errorMessage = nil
        guard let entry = entry else {
            refreshTask = nil
            return
        }

        let task = Task { await self.load(entry, courses: courses, generation: current) }
        refreshTask = task
        // Task 是单独创建的任务，父任务取消不会自动传递，因此显式把离页取消传给它。
        await withTaskCancellationHandler(operation: {
            await task.value
        }, onCancel: {
            task.cancel()
        })
        if generation == current { refreshTask = nil }
    }

    private func load(_ entry: LessonHistoryEntry, courses: [LessonCourse], generation current: UUID) async {
        do {
            try Task.checkCancellation()
            // 共享 service 才能拿到阅读页使用的保存队列。这里只排空已有保存，不产生新进度。
            // 与阅读页相同，即使旧版本保存失败，也继续 GET 以获得服务器的最新正文和恢复状态。
            await service.progressSaver(lessonId: entry.id).flush()
            try Task.checkCancellation()
            let loaded = try await service.lesson(id: entry.id)
            try Task.checkCancellation()
            guard loaded.id == entry.id else { throw APIError.invalidResponse }

            // 历史中的课程可能已经过时，所以用本次正文返回的 courseId 查标题与目录。
            let title = try await title(for: loaded.courseId, courses: courses)
            let navigation = LessonNavigationModel(lessonId: loaded.id, courseId: loaded.courseId, service: service)
            await navigation.load()
            try Task.checkCancellation()
            guard navigation.errorMessage == nil,
                  let index = navigation.lessons.firstIndex(where: { $0.id == loaded.id }) else {
                throw APIError.invalidResponse
            }
            guard generation == current else { return }
            // 等正文、课程、完整目录全部就绪才发布，避免把新课文与上一课的课次拼在一起。
            detail = loaded
            courseTitle = title
            lessonNumber = index + 1
        } catch is CancellationError {
            // 取消属于正常页面生命周期，不向用户显示失败；下一次 refresh 可以立即重试。
        } catch {
            guard generation == current, !Task.isCancelled else { return }
            errorMessage = "最近课文加载失败，请重试。"
        }
    }

    private func title(for courseId: String, courses: [LessonCourse]) async throws -> String {
        // 优先复用首页课程预览的数据，命中时完全不请求 /courses。
        if let course = courses.first(where: { $0.id == courseId }) { return course.title }
        var cursor: String?
        var seenCursors = Set<String>()
        var seenIDs = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await service.courses(afterId: cursor)
            try Task.checkCancellation()
            // 分页重叠时保留首次出现的课程；重复游标则报错，避免无限请求。
            for course in page.items where seenIDs.insert(course.id).inserted {
                if course.id == courseId { return course.title }
            }
            cursor = page.nextAfterId
            if let cursor = cursor, !seenCursors.insert(cursor).inserted { throw APIError.invalidResponse }
        } while cursor != nil
        throw APIError.invalidResponse
    }
}

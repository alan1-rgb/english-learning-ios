import Combine
import Foundation

/// 搜索结果保留父课程和原目录序号，点击可直接进入课文，筛选后编号也不会重新从 1 开始。
struct LessonCatalogSearchResult: Identifiable {
    struct ID: Hashable {
        let courseId: String
        let lessonId: String
    }
    let course: LessonCourse
    let lesson: LessonSummary
    let number: Int
    var id: ID { ID(courseId: course.id, lessonId: lesson.id) }
}

/// 接口没有全局搜索参数，因此逐页读取所有课程及其课文，再由视图即时筛选已经收到的结果。
/// 输入词变化不重发网络请求：目录本身与搜索词无关，慢响应也就不会覆盖较新的输入词。
@MainActor
final class LessonCatalogSearchModel: ObservableObject {
    @Published private(set) var courses: [LessonCourse] = []
    @Published private(set) var results: [LessonCatalogSearchResult] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isComplete = false
    @Published private(set) var errorMessage: String?

    private let fetchCourses: (String?) async throws -> ContentPage<LessonCourse>
    private let fetchLessons: (String, String?) async throws -> ContentPage<LessonSummary>
    private var coursePages: CursorListModel<LessonCourse>?
    private var lessonPages: [String: CursorListModel<LessonSummary>] = [:]
    private var task: Task<Void, Never>?
    private var generation = UUID()

    init(fetchCourses: @escaping (String?) async throws -> ContentPage<LessonCourse>,
         fetchLessons: @escaping (String, String?) async throws -> ContentPage<LessonSummary>) {
        self.fetchCourses = fetchCourses
        self.fetchLessons = fetchLessons
    }

    func start() {
        cancel()
        coursePages = CursorListModel(failureMessage: "课程搜索加载失败，请重试。", fetch: fetchCourses)
        launch()
    }

    func cancel(clearResults: Bool = true) {
        // 除了取消 Task，还换代并丢弃旧分页模型；不响应取消的网络也不能污染下一轮结果。
        generation = UUID()
        task?.cancel()
        task = nil
        coursePages = nil
        lessonPages = [:]
        // 推入详情时保留可见行，避免正在导航的 NavigationLink 因数据被清空而消失。
        if clearResults {
            courses = []
            results = []
        }
        isLoading = false
        isComplete = false
        errorMessage = nil
    }

    func retry() {
        guard !isLoading, errorMessage != nil else { return }
        // 保留成功页和失败游标，重试不会重新下载已完成的课程，也不会重复添加结果。
        launch()
    }

    /// 下拉刷新和测试均可等待本轮结束；取消、失败或全部读完都会结束等待。
    func waitForCurrentLoad() async { await task?.value }

    func matchingResults(query: String, filter: LessonRecordFilter,
                         history: [LessonHistoryEntry]) -> [LessonCatalogSearchResult] {
        results.filter {
            !LessonCatalogFilter.lessons([$0.lesson], courseTitle: $0.course.title,
                                         query: query, filter: filter, history: history).isEmpty
        }
    }

    private func launch() {
        guard let coursePages = coursePages else { return }
        let current = generation
        isLoading = true
        isComplete = false
        errorMessage = nil
        task = Task { [weak self] in
            guard let self = self else { return }
            defer { if self.generation == current { self.isLoading = false } }
            do {
                try await self.readAll(coursePages) { self.courses = coursePages.items }
                for course in coursePages.items {
                    try Task.checkCancellation()
                    guard self.generation == current else { return }
                    let pages: CursorListModel<LessonSummary>
                    if let existing = self.lessonPages[course.id] {
                        pages = existing
                    } else {
                        pages = CursorListModel(failureMessage: "课文搜索加载失败，请重试。") {
                            [fetchLessons = self.fetchLessons] cursor in
                            try await fetchLessons(course.id, cursor)
                        }
                        self.lessonPages[course.id] = pages
                    }
                    try await self.readAll(pages) { self.publishResults() }
                }
                guard self.generation == current else { return }
                self.isComplete = true
            } catch {
                guard self.generation == current, !Task.isCancelled else { return }
                // 服务主动取消但 Task 未取消时也提供重试，不能把不完整目录显示为“没有结果”。
                self.errorMessage = (error as? SearchFailure)?.message ?? "搜索已中断，请重试。"
            }
        }
    }

    private struct SearchFailure: Error { let message: String }

    private func readAll<Item: Decodable & Identifiable>(_ model: CursorListModel<Item>,
                                                        publish: () -> Void) async throws {
        if model.errorMessage != nil { await model.retry() } else { await model.loadIfNeeded() }
        try Task.checkCancellation()
        publish()
        if let message = model.errorMessage { throw SearchFailure(message: message) }
        guard model.hasLoaded else { throw CancellationError() }
        while let cursor = model.nextAfterId {
            try Task.checkCancellation()
            await model.loadMore()
            try Task.checkCancellation()
            publish()
            if let message = model.errorMessage { throw SearchFailure(message: message) }
            // CursorListModel 已处理重复游标；这里还处理服务直接取消、游标保持不变的情况。
            guard model.nextAfterId != cursor else { throw CancellationError() }
        }
    }

    private func publishResults() {
        results = courses.flatMap { course in
            (lessonPages[course.id]?.items ?? []).enumerated().map {
                LessonCatalogSearchResult(course: course, lesson: $0.element, number: $0.offset + 1)
            }
        }
    }
}

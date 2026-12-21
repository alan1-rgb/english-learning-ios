import SwiftUI

/// 默认显示课程卡；展开搜索并输入文字后，同时搜索所有课程名和课文名。
@MainActor
struct LessonsView: View {
    @StateObject private var model: CursorListModel<LessonCourse>
    @StateObject private var search: LessonCatalogSearchModel
    @ObservedObject var history: LessonHistoryStore
    @State private var query = ""
    @State private var showsSearch = false
    @State private var filter: LessonRecordFilter = .all
    private let service: LessonsService

    init(service: LessonsService, history: LessonHistoryStore) {
        self.service = service
        self.history = history
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程加载失败，请重试。", fetch: service.courses
        ))
        _search = StateObject(wrappedValue: LessonCatalogSearchModel(
            fetchCourses: service.courses, fetchLessons: { try await service.lessons(courseId: $0, afterId: $1) }
        ))
    }

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            Group {
                if hasQuery {
                    CatalogSearchResultsView(model: search, query: query, filter: filter,
                                             service: service, history: history)
                } else {
                    ContentListView(model: model, items: LessonCatalogFilter.courses(
                        model.items, query: "", filter: filter, history: history.entries
                    ), searchKey: filter.rawValue, isFiltering: filter != .all,
                                    loadingText: "正在读取课程…", emptyText: "暂无课程或匹配记录。",
                                    beforeRefresh: { await flushCatalogProgress(service: service, history: history) }) { course in
                        NavigationLink {
                            CourseLessonsView(course: course, service: service, history: history)
                        } label: {
                            LessonCatalogCourseRow(course: course)
                        }
                    }
                }
            }
            .safeAreaInset(edge: .top) {
                CatalogSearchControls(query: $query, filter: $filter, showsSearch: $showsSearch,
                                      prompt: "搜索课程名或课文名")
            }
            .navigationTitle("我的课程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showsSearch = true } label: { Image(systemName: "magnifyingglass") }
                        .accessibilityLabel("搜索课程和课文")
                        .accessibilityIdentifier("catalog.search.open")
                }
            }
            .tint(Tokens.Colors.primary)
            .onChange(of: hasQuery) { active in
                // 用户清空或取消时彻底清除搜索缓存；仅导航进详情时才保留行，维持 NavigationLink 稳定。
                if !active { search.cancel() }
            }
        }
    }
}

/// 首页课程卡和课文 Tab 复用同一个目录页，完成统计始终重新读取服务器。
@MainActor
struct CourseLessonsView: View {
    let course: LessonCourse
    let service: LessonsService
    @ObservedObject var history: LessonHistoryStore
    @StateObject private var model: CursorListModel<LessonSummary>
    @StateObject private var coursePages: CursorListModel<LessonCourse>
    @State private var query = ""
    @State private var showsSearch = false
    @State private var filter: LessonRecordFilter = .all

    // 从首页预览直接打开时，以课程名作页头，课文 Tab 自己的目录仍使用原标题。
    private let showsCourseTitle: Bool
    init(course: LessonCourse, service: LessonsService, history: LessonHistoryStore, showsCourseTitle: Bool = false) {
        self.showsCourseTitle = showsCourseTitle
        self.course = course
        self.service = service
        self.history = history
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课文目录加载失败，请重试。",
            fetch: { try await service.lessons(courseId: course.id, afterId: $0) }
        ))
        _coursePages = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程完成数更新失败，请下拉重试。", fetch: service.courses
        ))
    }

    private var currentCourse: LessonCourse { coursePages.items.first { $0.id == course.id } ?? course }

    var body: some View {
        ContentListView(model: model, items: LessonCatalogFilter.lessons(
            model.items, courseTitle: currentCourse.title, query: query, filter: filter, history: history.entries
        ), searchKey: query + filter.rawValue, isFiltering: !query.isEmpty || filter != .all,
                        loadingText: "正在读取课文目录…", emptyText: "暂无课文或匹配记录。",
                        beforeRefresh: refreshCourse) { lesson in
            NavigationLink {
                // 搜索与目录都直接复用 LessonView，保留同课程上一课、下一课所需的导航参数。
                LessonView(lessonId: lesson.id, courseId: course.id, courseTitle: currentCourse.title, service: service)
            } label: {
                LessonCatalogLessonRow(lesson: lesson,
                                       number: (model.items.firstIndex { $0.id == lesson.id } ?? 0) + 1)
            }
        }
        .safeAreaInset(edge: .top, alignment: .leading) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    Text(currentCourse.title)
                        .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                    Text("\(currentCourse.lessonCount) 课 · 已完成 \(currentCourse.completedCount) 课")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                    if let message = coursePages.errorMessage {
                        Text(message).foregroundStyle(Tokens.Colors.error)
                    }
                }
                .padding(.horizontal, Tokens.Spacing.lg)
                CatalogSearchControls(query: $query, filter: $filter, showsSearch: $showsSearch,
                                      prompt: "搜索课文名")
            }
            .background(Tokens.Colors.background)
        }
        .navigationTitle(showsCourseTitle ? currentCourse.title : "课程目录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showsSearch = true } label: { Image(systemName: "magnifyingglass") }
                    .accessibilityLabel("搜索课文")
            }
        }
    }

    private func refreshCourse() async {
        await flushCatalogProgress(service: service, history: history)
        guard !Task.isCancelled else { return }
        // 复用已有 courses 接口和分页器；目标课程可能在后页，不能只检查第一页。
        await coursePages.refresh()
        while !Task.isCancelled, coursePages.errorMessage == nil,
              !coursePages.items.contains(where: { $0.id == course.id }), let cursor = coursePages.nextAfterId {
            await coursePages.loadMore()
            if coursePages.nextAfterId == cursor { break }
        }
    }
}

/// 返回目录前排空同一 service 的保存队列，避免 GET 抢在离开课文时的 PUT 前面读到旧完成数。
@MainActor
private func flushCatalogProgress(service: LessonsService, history: LessonHistoryStore) async {
    for entry in history.entries {
        guard !Task.isCancelled else { return }
        await service.progressSaver(lessonId: entry.id).flush()
    }
}

private struct CatalogSearchControls: View {
    @Binding var query: String
    @Binding var filter: LessonRecordFilter
    @Binding var showsSearch: Bool
    let prompt: String
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            if showsSearch {
                HStack(spacing: Tokens.Spacing.xs) {
                    TextField(prompt, text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .speakerInputStyle(label: prompt)
                        .focused($searchFocused)
                        .accessibilityIdentifier("catalog.search")
                    Button("取消") {
                        // 收起与清空一起执行；空查询会移除搜索视图，并取消它持有的分页任务。
                        query = ""
                        showsSearch = false
                        searchFocused = false
                    }
                    .fixedSize()
                    .accessibilityIdentifier("catalog.search.cancel")
                }
                .onAppear { searchFocused = true }
            }
            Picker("记录筛选", selection: $filter) {
                ForEach(LessonRecordFilter.allCases) { value in Text(value.title).tag(value) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("catalog.filter")
        }
        .padding(.horizontal, Tokens.Spacing.lg)
        .padding(.vertical, Tokens.Spacing.xs)
        .background(Tokens.Colors.background)
    }
}

@MainActor
private struct CatalogSearchResultsView: View {
    @ObservedObject var model: LessonCatalogSearchModel
    let query: String
    let filter: LessonRecordFilter
    let service: LessonsService
    @ObservedObject var history: LessonHistoryStore

    var body: some View {
        let courses = LessonCatalogFilter.courses(model.courses, query: query, filter: filter, history: history.entries)
        let results = model.matchingResults(query: query, filter: filter, history: history.entries)
        List {
            if !courses.isEmpty {
                Section("课程") {
                    ForEach(courses) { course in
                        NavigationLink {
                            CourseLessonsView(course: course, service: service, history: history)
                        } label: { LessonCatalogCourseRow(course: course) }
                        .listRowBackground(Tokens.Colors.card)
                    }
                }
            }
            if !results.isEmpty {
                Section("课文") {
                    ForEach(results) { result in
                        NavigationLink {
                            LessonView(lessonId: result.lesson.id, courseId: result.course.id,
                                       courseTitle: result.course.title, service: service)
                        } label: {
                            LessonCatalogLessonRow(lesson: result.lesson, number: result.number,
                                                   courseTitle: result.course.title)
                        }
                        .listRowBackground(Tokens.Colors.card)
                    }
                }
            }
            if let message = model.errorMessage {
                // 已有部分搜索结果时用紧凑错误态，空白时用标准 230pt 错误卡片。
                AppStateView.error(
                    title: "搜索暂时失败",
                    message: message,
                    actionTitle: "重试搜索",
                    isRetrying: model.isLoading,
                    inCard: false,
                    compact: !courses.isEmpty || !results.isEmpty
                ) {
                    model.retry()
                }
                .listRowBackground(Tokens.Colors.card)
            } else if model.isLoading || !model.isComplete {
                AppStateView.loading(
                    message: "正在搜索全部课程与课文…",
                    inCard: false,
                    compact: !courses.isEmpty || !results.isEmpty
                )
                .listRowBackground(Tokens.Colors.card)
            } else if courses.isEmpty && results.isEmpty {
                AppStateView.empty(
                    symbol: "magnifyingglass",
                    title: "没有匹配结果",
                    message: "没有匹配的课程或课文，可尝试换个关键词或调整筛选。",
                    inCard: false
                )
                .listRowBackground(Tokens.Colors.card)
            }
        }
        .catalogListStyle()
        .task { await refresh() }
        .refreshable { await refresh(); await model.waitForCurrentLoad() }
        .onDisappear { model.cancel(clearResults: false) }
    }

    private func refresh() async {
        await flushCatalogProgress(service: service, history: history)
        guard !Task.isCancelled else { return }
        model.start()
    }
}

/// 筛选时自动读完分页；正常浏览保留手动加载入口，返回页面时重新请求服务器状态。
@MainActor
private struct ContentListView<Item: Decodable & Identifiable, Row: View>: View {
    @ObservedObject var model: CursorListModel<Item>
    let items: [Item]
    let searchKey: String
    let isFiltering: Bool
    let loadingText: String
    let emptyText: String
    let beforeRefresh: () async -> Void
    @ViewBuilder let row: (Item) -> Row
    @State private var actionTask: Task<Void, Never>?

    var body: some View {
        List {
            ForEach(items) { item in row(item).listRowBackground(Tokens.Colors.card) }
            if let message = model.errorMessage {
                // 无数据时展示标准 230pt 错误重试卡片；已有列表项时使用紧凑形态避免遮挡已有内容。
                AppStateView.error(
                    title: "暂时无法加载",
                    message: message,
                    actionTitle: "重试加载",
                    isRetrying: model.isLoading,
                    inCard: false,
                    compact: !items.isEmpty
                ) {
                    actionTask?.cancel()
                    actionTask = Task {
                        await model.retry()
                        if isFiltering { await model.loadRemainingPages() }
                    }
                }
                .listRowBackground(Tokens.Colors.card)
            } else if !model.hasLoaded || model.isLoading {
                AppStateView.loading(
                    message: loadingText,
                    inCard: false,
                    compact: !items.isEmpty
                )
                .listRowBackground(Tokens.Colors.card)
            } else if model.nextAfterId != nil {
                Button("加载更多") {
                    actionTask?.cancel()
                    actionTask = Task { await model.loadMore() }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Tokens.Colors.background)
            } else if items.isEmpty {
                AppStateView.empty(
                    symbol: "books.vertical",
                    title: "暂无内容",
                    message: emptyText,
                    inCard: false
                )
                .listRowBackground(Tokens.Colors.card)
            }
        }
        .catalogListStyle()
        // task 随页面消失或搜索条件改变而取消；刷新代次由 CursorListModel 隔离旧响应。
        .task(id: searchKey) { await refresh() }
        .refreshable { await refresh() }
        .onDisappear { actionTask?.cancel() }
    }

    private func refresh() async {
        actionTask?.cancel()
        await beforeRefresh()
        guard !Task.isCancelled else { return }
        await model.refresh()
        if isFiltering { await model.loadRemainingPages() }
    }
}

private extension View {
    /// 普通目录与搜索结果共用原生列表及同一套动态颜色，切换深色外观无需额外分支。
    func catalogListStyle() -> some View {
        listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Tokens.Colors.background)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .tint(Tokens.Colors.primary)
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
    }
}

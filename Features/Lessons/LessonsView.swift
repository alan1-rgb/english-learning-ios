import SwiftUI

/// 课文 Tab 保留“我的课程 → 课文目录”两级结构，每一级搜索对应的名称。
@MainActor
struct LessonsView: View {
    @StateObject private var model: CursorListModel<LessonCourse>
    @ObservedObject var history: LessonHistoryStore
    @State private var query = ""
    @State private var filter: LessonRecordFilter = .all
    private let service: LessonsService

    init(service: LessonsService, history: LessonHistoryStore) {
        self.service = service
        self.history = history
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程加载失败，请重试。", fetch: service.courses
        ))
    }

    var body: some View {
        NavigationStack {
            ContentListView(model: model, items: LessonCatalogFilter.courses(
                model.items, query: query, filter: filter, history: history.entries
            ), searchKey: query + filter.rawValue, isFiltering: !query.isEmpty || filter != .all,
                            loadingText: "正在读取课程…", emptyText: "暂无课程或匹配记录。") { course in
                NavigationLink {
                    CourseLessonsView(course: course, service: service, history: history)
                } label: {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text(course.title).fontWeight(.semibold)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                        Text(course.description.isEmpty ? "打开课文目录" : course.description)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                    }
                    .padding(.vertical, Tokens.Spacing.xs)
                }
            }
            .safeAreaInset(edge: .top) {
                CatalogSearchControls(query: $query, filter: $filter, prompt: "搜索课程名")
            }
            .navigationTitle("我的课程")
        }
    }
}

/// 首页课程卡和课文 Tab 复用同一个目录页面，不复制课文导航或播放器状态。
@MainActor
struct CourseLessonsView: View {
    let course: LessonCourse
    let service: LessonsService
    @ObservedObject var history: LessonHistoryStore
    @StateObject private var model: CursorListModel<LessonSummary>
    @State private var query = ""
    @State private var filter: LessonRecordFilter = .all

    init(course: LessonCourse, service: LessonsService, history: LessonHistoryStore) {
        self.course = course
        self.service = service
        self.history = history
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课文目录加载失败，请重试。",
            fetch: { try await service.lessons(courseId: course.id, afterId: $0) }
        ))
    }

    var body: some View {
        ContentListView(model: model, items: LessonCatalogFilter.lessons(
            model.items, courseTitle: course.title, query: query, filter: filter, history: history.entries
        ), searchKey: query + filter.rawValue, isFiltering: !query.isEmpty || filter != .all,
                        loadingText: "正在读取课文目录…", emptyText: "暂无课文或匹配记录。") { lesson in
            NavigationLink {
                // 继续带上课程 ID，让常驻播放器按同课程分页目录查找上一课和下一课。
                LessonView(lessonId: lesson.id, courseId: course.id, courseTitle: course.title, service: service)
            } label: {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text(lesson.title).fontWeight(.semibold)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                    Text("版本 \(lesson.currentVersion) · 更新于 \(lesson.updatedAtText)")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                .padding(.vertical, Tokens.Spacing.xs)
            }
        }
        .safeAreaInset(edge: .top, alignment: .leading) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text(course.title)
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                    .padding(.horizontal, Tokens.Spacing.lg)
                CatalogSearchControls(query: $query, filter: $filter, prompt: "搜索课程名或课文名")
            }
            .background(Tokens.Colors.background)
        }
        .navigationTitle("课程目录")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Speaker Search 节点未读取；这里只复用已测 Input 组件和现有颜色、间距令牌。
private struct CatalogSearchControls: View {
    @Binding var query: String
    @Binding var filter: LessonRecordFilter
    let prompt: String

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            TextField(prompt, text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .speakerInputStyle(label: prompt)
                .accessibilityIdentifier("catalog.search")
            // 菜单允许大字体完整显示“本机打开过”，避免分段控件在小屏截断标签。
            Picker("记录筛选", selection: $filter) {
                ForEach(LessonRecordFilter.allCases) { value in
                    Text(value.title).tag(value)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("catalog.filter")
            Text("记录仅来自本机打开时的进度快照。")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)
        }
        .padding(.horizontal, Tokens.Spacing.lg)
        .padding(.vertical, Tokens.Spacing.xs)
        .background(Tokens.Colors.background)
    }
}

/// 筛选后的空列表仍保留分页入口；有搜索条件时自动续取剩余页，避免误报“没有匹配”。
@MainActor
private struct ContentListView<Item: Decodable & Identifiable, Row: View>: View {
    @ObservedObject var model: CursorListModel<Item>
    let items: [Item]
    let searchKey: String
    let isFiltering: Bool
    let loadingText: String
    let emptyText: String
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        List {
            ForEach(items) { item in
                row(item).listRowBackground(Tokens.Colors.card)
            }
            if let message = model.errorMessage {
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    Text(message)
                    Button("重试加载") {
                        Task {
                            await model.retry()
                            if isFiltering { await model.loadRemainingPages() }
                        }
                    }
                        .disabled(model.isLoading)
                }
                .listRowBackground(Tokens.Colors.card)
            } else if !model.hasLoaded || model.isLoading {
                ProgressView(loadingText)
                    .listRowBackground(Tokens.Colors.background)
            } else if let cursor = model.nextAfterId {
                Button("加载更多") { Task { await model.loadMore() } }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Tokens.Colors.background)
                    .id(cursor)
                    .onAppear { Task { await model.loadMore() } }
            } else if items.isEmpty {
                Text(emptyText).foregroundStyle(Tokens.Colors.textSecondary)
                    .listRowBackground(Tokens.Colors.background)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .refreshable {
            await model.refresh()
            if isFiltering { await model.loadRemainingPages() }
        }
        .onAppear {
            Task {
                await model.loadIfNeeded()
                if isFiltering { await model.loadRemainingPages() }
            }
        }
        .onChange(of: searchKey) { _ in continueSearch() }
        // 只在分页取得新游标后续取；取消请求不会改变游标，因此不会因 loading 变回 false 而反复重发。
        .onChange(of: model.nextAfterId) { _ in continueSearch() }
    }

    private func continueSearch() {
        // 模型自带并发与错误闸门；失败后必须点“重试加载”，不会无限重发失败页。
        if isFiltering { Task { await model.loadRemainingPages() } }
    }
}

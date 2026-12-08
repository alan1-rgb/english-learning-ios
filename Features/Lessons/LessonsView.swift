import SwiftUI

/// 课文 Tab 从“我的课程”开始，进入课程后再看课文目录，保持 Web 的两级信息结构。
@MainActor
struct LessonsView: View {
    @StateObject private var model: CursorListModel<LessonCourse>
    private let service: LessonsService

    init(service: LessonsService) {
        self.service = service
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课程加载失败，请重试。", fetch: service.courses
        ))
    }

    var body: some View {
        NavigationStack {
            ContentListView(model: model, loadingText: "正在读取课程…", emptyText: "暂无课程。") { course in
                NavigationLink {
                    CourseLessonsView(course: course, service: service)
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
            .navigationTitle("我的课程")
        }
    }
}

@MainActor
private struct CourseLessonsView: View {
    let course: LessonCourse
    let service: LessonsService
    @StateObject private var model: CursorListModel<LessonSummary>

    init(course: LessonCourse, service: LessonsService) {
        self.course = course
        self.service = service
        _model = StateObject(wrappedValue: CursorListModel(
            failureMessage: "课文目录加载失败，请重试。",
            fetch: { try await service.lessons(courseId: course.id, afterId: $0) }
        ))
    }

    var body: some View {
        ContentListView(model: model, loadingText: "正在读取课文目录…", emptyText: "暂无课文。") { lesson in
            NavigationLink {
                // 带上课程 ID，常驻播放器才能按同一课程的分页目录找到上一课和下一课。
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
            Text(course.title)
                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                .padding(.horizontal, Tokens.Spacing.lg)
                .padding(.vertical, Tokens.Spacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colors.background)
        }
        .navigationTitle("课程目录")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// List 的末尾行出现时请求下一页；错误后只显示重试按钮，不因滚动而反复请求失败页。
@MainActor
private struct ContentListView<Item: Decodable & Identifiable, Row: View>: View {
    @ObservedObject var model: CursorListModel<Item>
    let loadingText: String
    let emptyText: String
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        List {
            ForEach(model.items) { item in
                row(item).listRowBackground(Tokens.Colors.card)
            }
            if let message = model.errorMessage {
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    Text(message)
                    Button("重试加载") { Task { await model.retry() } }
                        .disabled(model.isLoading)
                }
                .listRowBackground(Tokens.Colors.card)
            } else if !model.hasLoaded || model.isLoading {
                ProgressView(loadingText)
                    .listRowBackground(Tokens.Colors.background)
            } else if model.items.isEmpty {
                // iOS 本阶段没有新建/导入入口，所以不照抄 Web 中会指向不存在按钮的空态提示。
                Text(emptyText).foregroundStyle(Tokens.Colors.textSecondary)
                    .listRowBackground(Tokens.Colors.background)
            } else if let cursor = model.nextAfterId {
                Button("加载更多") { Task { await model.loadMore() } }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Tokens.Colors.background)
                    .id(cursor)
                    // 加载开始会把这一行替换成进度条；独立任务避免行移除时取消自己的请求。
                    .onAppear { Task { await model.loadMore() } }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .refreshable { await model.refresh() }
        // 首次读取由模型继续完成，切 Tab 不取消它；快速返回不会被旧任务的 isLoading 卡住。
        .onAppear { Task { await model.loadIfNeeded() } }
    }
}

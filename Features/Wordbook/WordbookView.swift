import SwiftUI

/// 词书管理只处理学习来源；收藏单词由独立生词本负责，进入此页不会额外请求收藏接口。
/// 页面按原型组织为：顶部引导说明 -> 单张分组词书卡片（左侧点击直接浏览词汇，右侧开关启用）。
/// 优先级调整与词书元数据详情收纳在行长按菜单和词书内单词页顶栏菜单中，既有功能全部可达。
@MainActor
struct WordbookView: View {
    @StateObject private var model: WordbookListModel
    @State private var showingCreate = false
    @State private var editingPriority: Wordbook?
    /// 通过长按菜单进入词书元数据详情页时记录目标词书 ID。
    @State private var detailBookID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(service: WordbookService) {
        _model = StateObject(wrappedValue: WordbookListModel(service: service))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                Text("打开开关选择词书，点名称浏览词书词汇。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)

                if let notice = model.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(Tokens.Colors.primary)
                }

                if let message = model.errorMessage {
                    WordbookErrorNotice(message: message) { await model.refresh() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .speakerCard()
                }

                if model.isLoading && model.books.isEmpty {
                    ProgressView("正在读取词书…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Tokens.Spacing.md)
                }

                if model.hasLoaded && model.books.isEmpty && model.errorMessage == nil {
                    emptyStateCard
                }

                if !model.books.isEmpty {
                    // 按原型把所有词书收敛到单张 Speaker 分组圆角卡片内，行间用 1pt 边框线分隔。
                    VStack(spacing: 0) {
                        ForEach(Array(model.books.enumerated()), id: \.element.id) { index, book in
                            bookRow(book)
                            if index < model.books.count - 1 {
                                Rectangle()
                                    .fill(Tokens.Colors.border)
                                    .frame(height: 1)
                                    .padding(.horizontal, Tokens.Spacing.sm)
                            }
                        }
                    }
                    .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                }
            }
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.md)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("词书管理")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingCreate = true } label: { Label("新建词书", systemImage: "plus") }
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("wordbook.create")
            }
        }
        .refreshable { await model.refresh() }
        .onAppear {
            // 返回管理页时只读回词书；词数仍采用服务器结果，不在界面中自行增减。
            Task { await model.refresh() }
        }
        .navigationDestination(isPresented: Binding(
            get: { detailBookID != nil },
            set: { if !$0 { detailBookID = nil } }
        )) {
            if let bookID = detailBookID {
                WordbookDetailView(bookID: bookID, model: model)
            }
        }
        .sheet(isPresented: $showingCreate) { WordbookCreateView(model: model) }
        .sheet(item: $editingPriority) { WordbookPriorityView(book: $0, model: model) }
        // 参考 swipe-flipping-cards 的 ease-out 300ms；仅对选书反馈应用，不对整个长列表翻转。
        .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: model.savingBookId)
    }

    /// 居中空状态卡片：与生词本共用 60×60 浅蓝图标块 + 标题 + 说明 + 操作按钮结构。
    private var emptyStateCard: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            Image(systemName: "books.vertical")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Tokens.Colors.primary)
                .frame(width: 60, height: 60)
                .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .accessibilityHidden(true)

            Text("暂无词书")
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)

            Text("新建一本词书，再搜索并添加想学的单词。")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .multilineTextAlignment(.center)

            Button("新建词书") { showingCreate = true }
                .buttonStyle(.appPrimary)
                .disabled(model.isBusy)
        }
        .frame(maxWidth: .infinity, minHeight: 230)
        .padding(Tokens.Spacing.lg)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }

    /// 单行词书：左侧点击直接推入词书内单词页，右侧放置启用开关；
    /// 优先级与词书详情保留在行长按菜单与单词页顶栏菜单中，避免拆成两排按钮占满屏幕。
    private func bookRow(_ book: Wordbook) -> some View {
        HStack(spacing: Tokens.Spacing.sm) {
            NavigationLink {
                WordbookWordsView(book: book, service: model.service, listModel: model) {
                    await model.refresh()
                }
            } label: {
                HStack(spacing: Tokens.Spacing.sm) {
                    // 按原型采用 40×40 浅蓝底圆角图标块，配色严格使用 Speaker surfaceBlue + primary。
                    Image(systemName: "book.closed.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Tokens.Colors.primary)
                        .frame(width: 40, height: 40)
                        .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(book.name)
                            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .multilineTextAlignment(.leading)
                        Text(WordbookPresentation.rowSubtitle(for: book))
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }

                    Spacer(minLength: 0)
                }
                .frame(minHeight: 60)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("浏览词书中的单词")
            .accessibilityIdentifier("wordbook.open.\(book.id)")

            if model.savingBookId == book.id {
                ProgressView()
                    .accessibilityLabel("正在保存选书设置")
            }

            WordbookEnabledToggle(book: book, model: model)
                .labelsHidden()
        }
        .padding(.vertical, Tokens.Spacing.xs)
        .padding(.horizontal, Tokens.Spacing.sm)
        // 长按词书行可直接调整优先级或查看来源/标签等元数据，保持既有功能 100% 可达。
        .contextMenu {
            Button {
                editingPriority = book
            } label: {
                Label("调整新词优先级", systemImage: "slider.horizontal.3")
            }
            .disabled(model.isBusy)

            Button {
                detailBookID = book.id
            } label: {
                Label("查看词书详情", systemImage: "info.circle")
            }
        }
    }
}

/// 同一个开关在卡片和详情中复用；保存仍交给原模型，保留串行请求和失败回滚行为。
@MainActor
private struct WordbookEnabledToggle: View {
    let book: Wordbook
    @ObservedObject var model: WordbookListModel

    var body: some View {
        Toggle("启用词书", isOn: Binding(
            get: { book.enabled },
            set: { enabled in
                Task { await model.select(bookId: book.id, enabled: enabled, priority: book.newWordPriority) }
            }
        ))
        .disabled(model.isBusy)
        .accessibilityLabel("启用\(book.name)")
        .accessibilityIdentifier("wordbook.enabled.\(book.id)")
    }
}

/// 只持有 ID 和列表模型，不复制一份词书状态；详情内保存或浏览加减词后会同步更新列表。
/// 设为 internal 作用域，让 WordbookWordsView 顶栏菜单也能直接复用同一套词书详情页。
@MainActor
struct WordbookDetailView: View {
    let bookID: String
    @ObservedObject var model: WordbookListModel
    @State private var editingPriority: Wordbook?

    var body: some View {
        List {
            if let book = model.books.first(where: { $0.id == bookID }) {
                Section {
                    Text(book.name)
                        .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .semibold)
                    Text("\(book.wordCount) 词")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                    WordbookEnabledToggle(book: book, model: model)
                    Button { editingPriority = book } label: {
                        LabeledContent("新词优先级", value: String(book.newWordPriority))
                    }
                    .disabled(model.isBusy)
                    NavigationLink("浏览单词") {
                        WordbookWordsView(book: book, service: model.service, listModel: model) {
                            await model.refresh()
                        }
                    }
                    if model.savingBookId == book.id { ProgressView("正在保存选书设置…") }
                }
                .listRowBackground(Tokens.Colors.card)
                Section("词书信息") {
                    // 元数据展示完整原值，缺失时说明未提供；不把词书标签误当成单词筛选标签。
                    metadata("来源", book.source)
                    metadata("类型", book.type)
                    metadata("标签", book.tags)
                    metadata("标识", book.bookKey)
                    metadata("来源版本", book.sourceVersion)
                    metadata("ID", book.id)
                }
                .listRowBackground(Tokens.Colors.card)
            } else {
                Text("词书已不在当前列表中，请返回刷新。")
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }
            if let message = model.errorMessage {
                WordbookErrorNotice(message: message) { await model.refresh() }
                    .listRowBackground(Tokens.Colors.card)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .navigationTitle("词书详情")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .sheet(item: $editingPriority) { WordbookPriorityView(book: $0, model: model) }
    }

    private func metadata(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(title)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textTertiary)
            Text(value.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? "未提供")
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 错误保留在页面内，用户可以阅读原始原因并明确重试，不用短暂弹窗掩盖失败。
struct WordbookErrorNotice: View {
    let message: String
    let retry: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(Tokens.Colors.error)
            Button("重试加载") { Task { await retry() } }
                .buttonStyle(.appSecondary)
        }
        .accessibilityIdentifier("wordbook.error")
    }
}

@MainActor
private struct WordbookCreateView: View {
    @ObservedObject var model: WordbookListModel
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("词书名称") {
                    TextField("例如：工作中遇到的单词", text: $name)
                        .disabled(model.isCreating)
                    Text("请输入简短、便于辨认的词书名称。")
                        .font(.footnote).foregroundStyle(Tokens.Colors.textTertiary)
                }
                if let message = model.errorMessage {
                    Text(message).foregroundStyle(Tokens.Colors.error)
                }
                if model.isCreating { ProgressView("正在创建…") }
            }
            .navigationTitle("新建词书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        Task { if await model.create(name: name) { dismiss() } }
                    }
                    .disabled(model.isBusy || WordbookInput.name(name) == nil)
                }
            }
        }
        .tint(Tokens.Colors.primary)
        .interactiveDismissDisabled(model.isCreating)
    }
}

/// 设为 internal 作用域，供词书列表长按菜单、词书详情页与词书内单词页顶栏菜单共同复用。
@MainActor
struct WordbookPriorityView: View {
    let book: Wordbook
    @ObservedObject var model: WordbookListModel
    @State private var value: String
    @Environment(\.dismiss) private var dismiss

    init(book: Wordbook, model: WordbookListModel) {
        self.book = book
        self.model = model
        _value = State(initialValue: String(book.newWordPriority))
    }

    private var priority: Int? {
        guard let number = Int(value), (0...1000).contains(number) else { return nil }
        return number
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(book.name) {
                    TextField("新词优先级（0–1000）", text: $value)
                        .keyboardType(.numberPad)
                        .disabled(model.isBusy)
                    Text("请输入 0–1000 的整数。优先级用于新词来源设置，复习仍按已有排期进行。")
                        .font(.footnote).foregroundStyle(Tokens.Colors.textTertiary)
                }
                if let message = model.errorMessage {
                    Text(message).foregroundStyle(Tokens.Colors.error)
                }
                if model.savingBookId != nil { ProgressView("正在保存…") }
            }
            .navigationTitle("新词优先级")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.isBusy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        // 表单打开期间列表可能刷新；保存时读取最新启用状态，避免旧快照覆盖新的开关值。
                        guard let priority = priority,
                              let current = model.books.first(where: { $0.id == book.id }) else { return }
                        Task {
                            await model.select(bookId: book.id, enabled: current.enabled, priority: priority)
                            if model.errorMessage == nil { dismiss() }
                        }
                    }
                    .disabled(model.isBusy || priority == nil)
                }
            }
        }
        .tint(Tokens.Colors.primary)
        .interactiveDismissDisabled(model.savingBookId != nil)
    }
}

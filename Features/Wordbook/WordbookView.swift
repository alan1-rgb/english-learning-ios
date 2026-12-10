import SwiftUI

/// 词书管理只处理学习来源；收藏单词由独立生词本负责，进入此页不会额外请求收藏接口。
/// 页面沿用上级 NavigationStack，词书详情与单词浏览都可逐级返回。
@MainActor
struct WordbookView: View {
    @StateObject private var model: WordbookListModel
    @State private var showingCreate = false
    @State private var editingPriority: Wordbook?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(service: WordbookService) {
        _model = StateObject(wrappedValue: WordbookListModel(service: service))
    }

    var body: some View {
        ScrollView {
            // 卡片之间只保留 8pt 间隔；紧凑排版不缩小开关和按钮的触摸区域。
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text("选择新词来源，安排自己的词书。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
                if let notice = model.notice { Text(notice).foregroundStyle(Tokens.Colors.primary) }
                if let message = model.errorMessage {
                    WordbookErrorNotice(message: message) { await model.refresh() }
                }
                if model.isLoading { ProgressView("正在读取词书…") }
                if model.hasLoaded && model.books.isEmpty {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        Label("暂无词书", systemImage: "books.vertical")
                            .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                        Text("新建一本词书，再搜索并添加想学的单词。")
                        // 空状态的主要操作使用共用主按钮，弹窗和创建流程继续沿用原有实现。
                        Button("新建词书") { showingCreate = true }
                            .buttonStyle(.appPrimary)
                            .disabled(model.isBusy)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .speakerCard()
                }
                ForEach(model.books) { book in bookCard(book) }
            }
            .padding(Tokens.Spacing.md)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("词书")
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
        .sheet(isPresented: $showingCreate) { WordbookCreateView(model: model) }
        .sheet(item: $editingPriority) { WordbookPriorityView(book: $0, model: model) }
        // 参考 swipe-flipping-cards 的 ease-out 300ms；仅对选书反馈应用，不对整个长列表翻转。
        .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: model.savingBookId)
    }

    private func bookCard(_ book: Wordbook) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            HStack(spacing: Tokens.Spacing.sm) {
                // 名称进入元数据详情；浏览单词保留独立入口，开关不会夹在导航链接内部。
                NavigationLink {
                    WordbookDetailView(bookID: book.id, model: model)
                } label: {
                    HStack(spacing: Tokens.Spacing.sm) {
                        Image(systemName: "book.closed.fill")
                            .foregroundStyle(Tokens.Colors.primary)
                            .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                            .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                            Text(book.name)
                                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                            Text("\(book.wordCount) 词")
                                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                                .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("查看词书来源、标签与设置")
                .accessibilityIdentifier("wordbook.details.\(book.id)")
                WordbookEnabledToggle(book: book, model: model)
                    .labelsHidden()
            }
            // 正常字号并排显示两个操作；辅助功能大字号放不下时自动上下排列，避免压缩文字。
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Tokens.Spacing.md) {
                    priorityButton(book)
                    Spacer(minLength: 0)
                    browseLink(book)
                }
                VStack(alignment: .leading, spacing: 0) {
                    priorityButton(book)
                    browseLink(book)
                }
            }
            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
            if model.savingBookId == book.id { ProgressView("正在保存选书设置…") }
        }
        // 管理卡只有两排操作，内边距缩为 8pt；保持相同 Speaker 表面与圆角。
        .padding(Tokens.Spacing.xs)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }

    private func priorityButton(_ book: Wordbook) -> some View {
        Button { editingPriority = book } label: {
            Label("优先级 \(book.newWordPriority)", systemImage: "slider.horizontal.3")
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .disabled(model.isBusy)
        .accessibilityLabel("新词优先级 \(book.newWordPriority)")
        .accessibilityIdentifier("wordbook.priority.\(book.id)")
    }

    private func browseLink(_ book: Wordbook) -> some View {
        NavigationLink {
            WordbookWordsView(book: book, service: model.service) { await model.refresh() }
        } label: {
            Label("浏览单词", systemImage: "chevron.right")
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .accessibilityIdentifier("wordbook.open.\(book.id)")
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
@MainActor
private struct WordbookDetailView: View {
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
                    WordbookEnabledToggle(book: book, model: model)
                    Button { editingPriority = book } label: {
                        LabeledContent("新词优先级", value: String(book.newWordPriority))
                    }
                    .disabled(model.isBusy)
                    NavigationLink("浏览单词") {
                        WordbookWordsView(book: book, service: model.service) { await model.refresh() }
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
            }
            if let message = model.errorMessage {
                WordbookErrorNotice(message: message) { await model.refresh() }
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
                // 使用动态主文字色降低透明度，兼顾浅色、深色表面的说明文字可读性。
                .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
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
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(message)
            Button("重试加载") { Task { await retry() } }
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
                        .font(.footnote).foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
                }
                if let message = model.errorMessage { Text(message) }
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

@MainActor
private struct WordbookPriorityView: View {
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
                        .font(.footnote).foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
                }
                if let message = model.errorMessage { Text(message) }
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

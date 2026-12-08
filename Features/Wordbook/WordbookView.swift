import SwiftUI

/// 生词本沿用 Study 的 NavigationStack，只向栈内推入页面，不增加新的底部 Tab。
@MainActor
struct WordbookView: View {
    @StateObject private var model: WordbookListModel
    // 课文收藏与词书成员是后端的不同资源；现有生词本页同时展示它们，收藏后可以直接读回。
    @StateObject private var favorites: WordbookFavoritesModel
    @State private var showingCreate = false
    @State private var editingPriority: Wordbook?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(service: WordbookService) {
        _model = StateObject(wrappedValue: WordbookListModel(service: service))
        _favorites = StateObject(wrappedValue: WordbookFavoritesModel(service: service))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                favoriteWords
                Text("选择新词来源，安排自己的词书。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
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
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("生词本")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingCreate = true } label: { Label("新建词书", systemImage: "plus") }
                    .disabled(model.isBusy)
                    .accessibilityIdentifier("wordbook.create")
            }
        }
        .refreshable {
            await favorites.refresh()
            await model.refresh()
        }
        .onAppear {
            // 返回生词本重新读回服务端收藏，确保课文 sheet 中刚保存的单词立即可见。
            Task { await favorites.refresh() }
            Task { await model.refresh() }
        }
        .sheet(isPresented: $showingCreate) { WordbookCreateView(model: model) }
        .sheet(item: $editingPriority) { WordbookPriorityView(book: $0, model: model) }
        // 参考 swipe-flipping-cards 的 ease-out 300ms；仅对选书反馈应用，不对整个长列表翻转。
        .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: model.savingBookId)
    }

    private var favoriteWords: some View {
        LearningContentSection("生词收藏") {
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                if favorites.isLoading { ProgressView("正在读取收藏…") }
                if favorites.hasLoaded && favorites.words.isEmpty {
                    Text("暂无收藏，可在课文中点词并收藏到生词本。")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
                ForEach(favorites.words) { word in
                    NavigationLink {
                        // 收藏列表继续打开同一个词典详情，不复制释义、发音和加入词书逻辑。
                        DictionaryWordDetailView(wordID: word.id, service: DictionaryService(client: model.service.client))
                    } label: {
                        DictionaryResultRow(word: word)
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
                if let error = favorites.errorMessage {
                    Text(error).foregroundStyle(Tokens.Colors.error)
                    Button("重试读取收藏") {
                        Task { await favorites.retry() }
                    }
                    .disabled(favorites.isLoading)
                }
                if favorites.nextAfterId != nil {
                    Button("加载更多收藏") { Task { await favorites.loadNext() } }
                        .disabled(favorites.isLoading)
                }
            }
        }
        .accessibilityIdentifier("wordbook.favorites")
    }

    private func bookCard(_ book: Wordbook) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            NavigationLink {
                WordbookWordsView(book: book, service: model.service) {
                    await model.refresh()
                }
            } label: {
                HStack(alignment: .top, spacing: Tokens.Spacing.md) {
                    WordbookCover()
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text(book.name)
                            .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                        Text("\(book.wordCount) 词")
                            .foregroundStyle(Tokens.Colors.textSecondary)
                        Label("浏览单词", systemImage: "chevron.right")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("wordbook.open.\(book.id)")

            Toggle(book.enabled ? "已启用" : "未启用", isOn: Binding(
                get: { book.enabled },
                set: { enabled in
                    Task { await model.select(bookId: book.id, enabled: enabled, priority: book.newWordPriority) }
                }
            ))
            .disabled(model.isBusy)
            .accessibilityIdentifier("wordbook.enabled.\(book.id)")
            Button {
                editingPriority = book
            } label: {
                HStack {
                    Text("新词优先级：\(book.newWordPriority)")
                    Spacer()
                    Image(systemName: "slider.horizontal.3")
                }
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(model.isBusy)
            .accessibilityIdentifier("wordbook.priority.\(book.id)")
            if model.savingBookId == book.id { ProgressView("正在保存选书设置…") }
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text("来源：\(metadata(book.source)) · 类型：\(metadata(book.type))")
                Text("来源版本：\(metadata(book.sourceVersion))")
                Text("标签：\(metadata(book.tags))")
                // 同时提供 bookKey 与 ID 便于区分同名词书；这些是服务端原值，不自行生成。
                Text("标识：\(metadata(book.bookKey))")
                Text("ID：\(book.id)")
            }
            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            .foregroundStyle(Tokens.Colors.textSecondary)
            .textSelection(.enabled)
        }
        // 词书卡的信息和开关保持原结构，外壳统一为 Speaker 表面与 Tokens 的 16pt 留白。
        .speakerCard()
    }

    private func metadata(_ value: String?) -> String {
        guard let value = value, !value.isEmpty else { return "未提供" }
        return value
    }
}

/// 参考图的前后层叠书封转为无版权图片的语义图标；使用现有主题色适配深色模式。
private struct WordbookCover: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Tokens.Radius.button)
                .fill(Tokens.Colors.primary.opacity(0.18))
                .rotationEffect(.degrees(-Tokens.Flashcard.rearAngle))
                .offset(x: -4, y: 3)
            RoundedRectangle(cornerRadius: Tokens.Radius.button)
                .fill(Tokens.Colors.primary.opacity(0.28))
                .rotationEffect(.degrees(Tokens.Flashcard.rearAngle))
                .offset(x: 4, y: 3)
            RoundedRectangle(cornerRadius: Tokens.Radius.button).fill(Tokens.Colors.primary)
            Image(systemName: "book.closed")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Tokens.Colors.onPrimary)
        }
        .frame(width: 64, height: 82)
        .padding(.horizontal, Tokens.Spacing.xs)
        .accessibilityHidden(true)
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
                        .font(.footnote).foregroundStyle(Tokens.Colors.textSecondary)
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
                        .font(.footnote).foregroundStyle(Tokens.Colors.textSecondary)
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
                        guard let priority = priority else { return }
                        Task {
                            await model.select(bookId: book.id, enabled: book.enabled, priority: priority)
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

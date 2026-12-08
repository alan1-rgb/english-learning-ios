import SwiftUI

/// 搜索加词留在词书页面内，浏览与搜索各显示自己的状态，网络失败不会清空已浏览的词条。
@MainActor
struct WordbookWordsView: View {
    @StateObject private var model: WordbookWordsModel
    @State private var tagDraft = ""
    @State private var pendingRemoval: WordbookWord?

    init(book: Wordbook, service: WordbookService, membershipChanged: @escaping () async -> Void) {
        _model = StateObject(wrappedValue: WordbookWordsModel(
            book: book, service: service, membershipChanged: membershipChanged
        ))
    }

    var body: some View {
        List {
            Section {
                Text(WordbookInput.removalMessage)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                if !model.book.showsMembershipControls {
                    Text("公共词书可浏览和选用；如需自行加词或移词，请新建词书。")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
            }
            if model.book.showsMembershipControls { searchSection }
            if let notice = model.notice {
                Section { Text(notice).foregroundStyle(Tokens.Colors.primary) }
            }
            if let message = model.mutationError {
                Section { Text(message).accessibilityIdentifier("wordbook.mutationError") }
            }
            filterSection
            Section("词书内单词") {
                ForEach(model.words) { word in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        WordbookWordRow(word: word)
                        if model.book.showsMembershipControls {
                            Button("移出词书", role: .destructive) { pendingRemoval = word }
                                .buttonStyle(.borderless)
                                .disabled(model.isMutating || model.isLoading)
                                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                                .accessibilityLabel("将 \(word.word) 移出词书")
                        }
                        if model.mutatingWordId == word.id { ProgressView("正在更新…") }
                    }
                    .listRowBackground(Tokens.Colors.card)
                }
                if let message = model.errorMessage {
                    WordbookErrorNotice(message: message) { await model.retry() }
                }
                if model.isLoading {
                    ProgressView("正在读取单词…")
                } else if model.hasLoaded && model.words.isEmpty && model.errorMessage == nil {
                    Text(model.tag.isEmpty ? "这本词书还没有单词。" : "当前标签下没有单词。")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                if model.hasLoaded && model.nextAfterId != nil && model.errorMessage == nil {
                    // 显式加载按钮不依赖行 onAppear，刷新或删光当前页时也能继续使用服务器游标。
                    Button("加载更多（每页 50 词）") { Task { await model.loadMore() } }
                        .disabled(model.isLoading || model.isMutating)
                        .accessibilityIdentifier("wordbook.loadMore")
                } else if model.hasLoaded && !model.words.isEmpty && model.errorMessage == nil && !model.isLoading {
                    Text("已加载全部单词").foregroundStyle(Tokens.Colors.textSecondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle(model.book.name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .onAppear { Task { await model.loadIfNeeded() } }
        .confirmationDialog(
            "移出词书", isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            ), titleVisibility: .visible, presenting: pendingRemoval
        ) { word in
            Button("移除 \(word.word)", role: .destructive) {
                Task { await model.remove(word) }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text(WordbookInput.removalMessage)
        }
    }

    private var searchSection: some View {
        Section("搜索并添加单词") {
            TextField("输入单词或词形", text: Binding(
                get: { model.searchQuery }, set: model.updateSearchQuery
            ))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit { Task { await model.search() } }
            Button("查找单词") { Task { await model.search() } }
                .disabled(model.isSearching || WordbookInput.name(model.searchQuery) == nil)
            if model.isSearching { ProgressView("正在查词…") }
            if let message = model.searchError { Text(message) }
            if model.hasSearched && model.searchResults.isEmpty {
                Text("没有找到匹配的单词，请检查拼写后再试。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
            ForEach(model.searchResults) { word in
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    WordbookWordRow(word: word)
                    Button(model.isKnownMember(word.id) ? "已在词书中" : "加入这本词书") {
                        Task { await model.add(word) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isLoading || model.isMutating || model.isKnownMember(word.id))
                    .accessibilityLabel("\(word.word)，\(model.isKnownMember(word.id) ? "已在词书中" : "加入这本词书")")
                    if model.mutatingWordId == word.id { ProgressView("正在更新…") }
                }
                .listRowBackground(Tokens.Colors.card)
            }
        }
    }

    private var filterSection: some View {
        Section {
            TextField("原始标签，例如 cet4；留空显示全部", text: $tagDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(model.isMutating)
            Button("应用标签") { Task { await model.applyTag(tagDraft) } }
                .disabled(model.isMutating)
            if let message = model.tagError { Text(message) }
            if !model.tag.isEmpty {
                // 当前筛选以可关闭 Chip 展示；清除仍走原来的模型方法，保持分页重载语义。
                AppTag(title: model.tag) {
                    tagDraft = ""
                    Task { await model.applyTag("") }
                }
                .disabled(model.isMutating)
            }
        } header: {
            Text("按标签筛选")
        } footer: {
            Text("填写单个标签，区分大小写；筛选单词自身的标签。")
        }
    }
}

/// 搜索和分页行共用释义转换，保持词、音标、简释的顺序，并让长释义自然换行。
private struct WordbookWordRow: View {
    let word: WordbookWord

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(word.word)
                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
            if let phonetic = StudyText.readable(word.phonetic) {
                Text(phonetic).foregroundStyle(Tokens.Colors.textSecondary)
            }
            Text(word.summary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Tokens.Spacing.xs)
        .textSelection(.enabled)
    }
}

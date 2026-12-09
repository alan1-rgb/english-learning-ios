import SwiftUI

/// 搜索与分页继续使用原模型；标签目录独立读取，目录失败不会清空已经浏览的词条。
@MainActor
struct WordbookWordsView: View {
    @StateObject private var model: WordbookWordsModel
    @StateObject private var tags: DictionaryTagsModel
    @State private var pendingRemoval: WordbookWord?
    @State private var showingHelp = false
    private let dictionaryService: DictionaryService

    init(book: Wordbook, service: WordbookService, membershipChanged: @escaping () async -> Void) {
        let dictionaryService = DictionaryService(client: service.client)
        self.dictionaryService = dictionaryService
        _model = StateObject(wrappedValue: WordbookWordsModel(
            book: book, service: service, membershipChanged: membershipChanged
        ))
        // 复用已有共享词库目录接口，不从 book.tags 猜测标签，也不下载整本词书来推算目录。
        _tags = StateObject(wrappedValue: DictionaryTagsModel(fetch: { try await dictionaryService.tags() }))
    }

    var body: some View {
        List {
            filterSection
            if model.book.showsMembershipControls { searchSection }
            if let notice = model.notice {
                Section { Text(notice).foregroundStyle(Tokens.Colors.primary) }
            }
            if let message = model.mutationError {
                Section { Text(message).accessibilityIdentifier("wordbook.mutationError") }
            }
            Section("词书内单词") {
                ForEach(model.words) { word in
                    HStack(spacing: Tokens.Spacing.xs) {
                        wordLink(word)
                        if model.book.showsMembershipControls {
                            // 移除收进独立菜单，不再每个词额外占一行；仍弹出原来的二次确认。
                            Menu {
                                Button("移出词书", role: .destructive) { pendingRemoval = word }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                            }
                            .disabled(model.isMutating || model.isLoading)
                            .accessibilityLabel("\(word.word)的词书操作")
                        }
                        if model.mutatingWordId == word.id {
                            ProgressView().accessibilityLabel("正在更新\(word.word)")
                        }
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
                        .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
                }
                if model.hasLoaded && model.nextAfterId != nil && model.errorMessage == nil {
                    // 显式加载按钮继续原样回传服务器游标，不能用标签数量或当前页长判断结束。
                    Button("加载更多（每页 50 词）") { Task { await model.loadMore() } }
                        .disabled(model.isLoading || model.isMutating)
                        .accessibilityIdentifier("wordbook.loadMore")
                } else if model.hasLoaded && !model.words.isEmpty && model.errorMessage == nil && !model.isLoading {
                    Text("已加载全部单词").foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle(model.book.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showingHelp = true } label: {
                    Label("词书浏览说明", systemImage: "questionmark.circle")
                }
                .accessibilityIdentifier("wordbook.help")
            }
        }
        .sheet(isPresented: $showingHelp) { helpSheet }
        .refreshable { await model.refresh() }
        .onAppear { Task { await model.loadIfNeeded() } }
        // 标签与单词各自加载，慢速目录请求不会挡住首屏分页；返回详情后只按需加载。
        .task { await tags.loadIfNeeded() }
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
        Section {
            // 自建词书仍可查词和加词；默认收起操作区，让进入页面时先看到词条。
            DisclosureGroup("搜索并添加单词") {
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
                        .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
                }
                ForEach(model.searchResults) { word in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        wordLink(word)
                        Button(model.isKnownMember(word.id) ? "已在词书中" : "加入这本词书") {
                            Task { await model.add(word) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.isLoading || model.isMutating || model.isKnownMember(word.id))
                        .accessibilityLabel("\(word.word)，\(model.isKnownMember(word.id) ? "已在词书中" : "加入这本词书")")
                        if model.mutatingWordId == word.id { ProgressView("正在更新…") }
                    }
                }
            }
        }
        .listRowBackground(Tokens.Colors.card)
    }

    private var filterSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Tokens.Spacing.xs) {
                    tagButton("", title: "全部")
                    ForEach(tags.tags) { item in
                        // 目录计数属于整个共享词库，此处不展示它，避免误认为是这本词书的词数。
                        tagButton(item.tag, title: item.tag)
                    }
                }
            }
            .accessibilityIdentifier("wordbook.tags")
            if tags.isLoading { ProgressView("正在读取标签…") }
            if let message = tags.errorMessage {
                Text(message)
                Button("重试读取标签") { Task { await tags.refresh() } }
                    .disabled(tags.isLoading)
            } else if tags.hasLoaded && tags.tags.isEmpty {
                Text("暂无可用标签")
                    .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
            }
            if let message = model.tagError { Text(message) }
        } header: {
            Text("标签")
        }
        .listRowBackground(Tokens.Colors.card)
    }

    private func tagButton(_ value: String, title: String) -> some View {
        let selected = model.tag == value
        return Button { Task { await model.applyTag(value) } } label: {
            HStack(spacing: Tokens.Spacing.xxs) {
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                Text(title).fixedSize(horizontal: true, vertical: false)
            }
            .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline)
            .padding(.horizontal, Tokens.Spacing.sm)
            .padding(.vertical, Tokens.Spacing.xs)
            .foregroundStyle(selected ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
            .background(selected ? Tokens.Colors.primary : Tokens.Colors.background, in: Capsule())
            // 胶囊外观紧凑，实际可点击高度仍达到 44pt；选中同时有勾选和 VoiceOver 状态。
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isMutating)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func wordLink(_ word: WordbookWord) -> some View {
        NavigationLink {
            // 使用已有完整词典详情，朗读、释义、收藏等行为保持一致；列表不复制完整词条页。
            DictionaryWordDetailView(wordID: word.id, service: dictionaryService)
        } label: {
            WordbookWordRow(word: word)
        }
        .accessibilityIdentifier("wordbook.word.\(word.id)")
    }

    private var helpSheet: some View {
        NavigationStack {
            List {
                Section("浏览与筛选") {
                    Text("轻点单词查看完整释义和发音。向左滑动标签栏可查看更多标签，选择“全部”可清除筛选。")
                    Text("标签来自共享词库，不是本词书专属目录。筛选仅返回这本词书内匹配的单词，部分标签可能没有结果。")
                    Text(tags.explanation)
                    Text("标签按原文区分大小写。每次加载 50 词，可使用列表底部的“加载更多”继续浏览。")
                }
                .listRowBackground(Tokens.Colors.card)
                Section("词书成员") {
                    if model.book.showsMembershipControls {
                        Text("展开“搜索并添加单词”可查词并加入本词书。单词旁的更多菜单可移出词书。")
                    } else {
                        Text("公共词书可浏览和选用；如需自行加词或移词，请新建词书。")
                    }
                    Text(WordbookInput.removalMessage)
                }
                .listRowBackground(Tokens.Colors.card)
            }
            .scrollContentBackground(.hidden)
            .background(Tokens.Colors.background)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .navigationTitle("词书浏览说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingHelp = false }
                }
            }
        }
        .tint(Tokens.Colors.primary)
    }
}

/// 普通字号将多行释义合并为紧凑摘要；辅助功能字号允许完整换行，完整原文始终留在详情页。
private struct WordbookWordRow: View {
    let word: WordbookWord
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                    wordTitle
                    phonetic
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    wordTitle
                    phonetic
                }
            }
            Text(word.compactSummary)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Tokens.Spacing.xxs)
        .foregroundStyle(Tokens.Colors.textPrimary)
    }

    private var wordTitle: some View {
        Text(word.word)
            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
            // 常规词行把词头保持一行，完整长词留给详情；辅助大字号仍允许自然展开。
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private var phonetic: some View {
        if let value = StudyText.readable(word.phonetic) {
            Text(value)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                // 与卡片说明一致，用 Speaker 动态主文字色派生层级，避免深色下灰字难辨。
                .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.7))
        }
    }
}

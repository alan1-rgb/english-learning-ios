import SwiftUI

/// 搜索与分页继续使用原模型；标签目录独立读取，目录失败不会清空已经浏览的词条。
/// 单行词条右侧新增独立 44×44 发音按钮（复用 DictionaryPronunciationModel），
/// 顶栏菜单支持直达词书详情、优先级调整与浏览说明。
@MainActor
struct WordbookWordsView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    /// 用单个路由枚举承接词条详情与词书详情的 push，避开 iOS 16 同级多 navigationDestination 冲突。
    private enum Destination: Equatable {
        case word(String)
        case bookDetail
    }

    @StateObject private var model: WordbookWordsModel
    @StateObject private var tags: DictionaryTagsModel
    /// 整个词书单词页共用一台发音播放器，避免连续点击多行时多个声音叠加。
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @State private var pendingRemoval: WordbookWord?
    @State private var showingHelp = false
    @State private var showingPriority = false
    @State private var destination: Destination?
    /// 记录当前正在播报的词条 ID，仅把对应行的发音图标切为停止态。
    @State private var speakingWordID: String?
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let dictionaryService: DictionaryService
    /// 可选传入上级列表模型；存在时可在顶栏菜单直接编辑优先级或查看词书元数据详情。
    private let listModel: WordbookListModel?

    init(
        book: Wordbook,
        service: WordbookService,
        listModel: WordbookListModel? = nil,
        membershipChanged: @escaping () async -> Void
    ) {
        let dictionaryService = DictionaryService(client: service.client)
        self.dictionaryService = dictionaryService
        self.listModel = listModel
        _model = StateObject(wrappedValue: WordbookWordsModel(
            book: book, service: service, membershipChanged: membershipChanged
        ))
        // 复用已有共享词库目录接口，不从 book.tags 猜测标签，也不下载整本词书来推算目录。
        _tags = StateObject(wrappedValue: DictionaryTagsModel(fetch: { try await dictionaryService.tags() }))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: dictionaryService))
    }

    var body: some View {
        List {
            filterSection
            if model.book.showsMembershipControls { searchSection }
            if let notice = model.notice {
                Section {
                    Text(notice).foregroundStyle(palette.accentText.color)
                }
                .listRowBackground(palette.card.color)
            }
            if let message = model.mutationError {
                Section {
                    Text(message)
                        .foregroundStyle(palette.error.color)
                        .accessibilityIdentifier("wordbook.mutationError")
                }
                .listRowBackground(palette.card.color)
            }
            Section("词书内单词") {
                if let notice = pronunciation.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(palette.textSecondary.color)
                        .listRowBackground(palette.card.color)
                }
                ForEach(model.words) { word in
                    wordListRow(word)
                        .listRowBackground(palette.card.color)
                }
                if let message = model.errorMessage {
                    AppStateView.error(
                        title: "词书单词加载失败",
                        message: message,
                        actionTitle: "重试加载",
                        isRetrying: model.isLoading,
                        inCard: false,
                        compact: !model.words.isEmpty
                    ) {
                        Task { await model.retry() }
                    }
                    .accessibilityIdentifier("wordbook.error")
                    .listRowBackground(palette.card.color)
                }
                if model.isLoading {
                    AppStateView.loading(
                        message: "正在读取单词…",
                        inCard: false,
                        compact: !model.words.isEmpty
                    )
                    .listRowBackground(palette.card.color)
                } else if model.hasLoaded && model.words.isEmpty && model.errorMessage == nil {
                    AppStateView.empty(
                        symbol: "book.closed",
                        title: "暂无单词",
                        message: model.tag.isEmpty ? "这本词书还没有单词。" : "当前标签下没有单词。",
                        inCard: false
                    )
                    .listRowBackground(palette.card.color)
                }
                if model.hasLoaded && model.nextAfterId != nil && model.errorMessage == nil {
                    // 显式加载按钮继续原样回传服务器游标，不能用标签数量或当前页长判断结束。
                    Button("加载更多（每页 50 词）") { Task { await model.loadMore() } }
                        .disabled(model.isLoading || model.isMutating)
                        .accessibilityIdentifier("wordbook.loadMore")
                        .listRowBackground(palette.card.color)
                } else if model.hasLoaded && !model.words.isEmpty && model.errorMessage == nil && !model.isLoading {
                    Text("已加载全部单词")
                        .foregroundStyle(palette.textSecondary.color)
                        .listRowBackground(palette.card.color)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle(model.book.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if listModel != nil {
                    // 从词书名称直接进入单词页后，把“优先级 / 词书详情 / 浏览说明”统一收进顶栏更多菜单。
                    Menu {
                        Button {
                            showingPriority = true
                        } label: {
                            Label("调整新词优先级", systemImage: "slider.horizontal.3")
                        }
                        Button {
                            stopPronunciation()
                            destination = .bookDetail
                        } label: {
                            Label("词书详情", systemImage: "info.circle")
                        }
                        Button {
                            showingHelp = true
                        } label: {
                            Label("词书浏览说明", systemImage: "questionmark.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("词书更多操作")
                    .accessibilityIdentifier("wordbook.help")
                } else {
                    Button { showingHelp = true } label: {
                        Label("词书浏览说明", systemImage: "questionmark.circle")
                    }
                    .accessibilityIdentifier("wordbook.help")
                }
            }
        }
        .navigationDestination(isPresented: Binding(
            get: { destination != nil },
            set: { if !$0 { destination = nil } }
        )) {
            switch destination {
            case .word(let wordID):
                // 使用已有完整词典详情，朗读、释义、收藏等行为保持一致；列表不复制完整词条页。
                DictionaryWordDetailView(wordID: wordID, service: dictionaryService)
            case .bookDetail:
                if let listModel {
                    WordbookDetailView(bookID: model.book.id, model: listModel)
                }
            case nil:
                EmptyView()
            }
        }
        .sheet(isPresented: $showingHelp) { helpSheet }
        .sheet(isPresented: $showingPriority) {
            if let listModel {
                let currentBook = listModel.books.first(where: { $0.id == model.book.id }) ?? model.book
                WordbookPriorityView(book: currentBook, model: listModel)
            }
        }
        .refreshable { await model.refresh() }
        .onAppear { Task { await model.loadIfNeeded() } }
        // 标签与单词各自加载，慢速目录请求不会挡住首屏分页；返回详情后只按需加载。
        .task { await tags.loadIfNeeded() }
        .onDisappear { stopPronunciation() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { stopPronunciation() }
        }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in stopPronunciation() }
        .onChange(of: pronunciation.isBusy) { busy in
            if !busy { speakingWordID = nil }
        }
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

    private func stopPronunciation() {
        pronunciation.stop()
        speakingWordID = nil
    }

    /// 单条词书单词行：左点击区进入完整单词详情，右 44×44 发音按钮独立播报/停止，
    /// 自建词书继续保留移出菜单与保存中指示器。
    @ViewBuilder
    private func wordListRow(_ word: WordbookWord) -> some View {
        let isSpeaking = speakingWordID == word.id && pronunciation.isBusy
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    wordOpenButton(word)
                    rowTrailingControls(word, isSpeaking: isSpeaking)
                }
            } else {
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    wordOpenButton(word)
                    rowTrailingControls(word, isSpeaking: isSpeaking)
                }
            }
        }
        .listRowInsets(EdgeInsets(
            top: Tokens.Spacing.xs,
            leading: Tokens.Spacing.md,
            bottom: Tokens.Spacing.xs,
            trailing: Tokens.Spacing.xs
        ))
    }

    private func wordOpenButton(_ word: WordbookWord) -> some View {
        Button {
            stopPronunciation()
            destination = .word(word.id)
        } label: {
            WordbookWordRow(word: word)
                .contentShape(Rectangle())
        }
        // List 同一行内并列多个 Button 时，必须使用 .borderless，否则点击会整行触发全部按钮。
        .buttonStyle(.borderless)
        .accessibilityHint("查看单词详情")
        .accessibilityIdentifier("wordbook.word.\(word.id)")
    }

    private func rowTrailingControls(_ word: WordbookWord, isSpeaking: Bool) -> some View {
        HStack(spacing: 0) {
            Button {
                if isSpeaking {
                    stopPronunciation()
                } else {
                    speakingWordID = word.id
                    pronunciation.play(word: word.dictionaryWord, accent: session.readingPreferences.pronunciationAccent)
                }
            } label: {
                Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                    .font(.body)
                    .foregroundStyle(palette.accentText.color)
                    .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isSpeaking ? "停止朗读 \(word.word)" : "朗读 \(word.word)")
            .accessibilityHint("按照当前发音偏好朗读这个单词")
            .accessibilityIdentifier("wordbook.word.pronunciation.\(word.id)")

            if model.book.showsMembershipControls {
                // 移除收进独立菜单，不再每个词额外占一行；仍弹出原来的二次确认。
                Menu {
                    Button("移出词书", role: .destructive) { pendingRemoval = word }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(palette.textSecondary.color)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                }
                .disabled(model.isMutating || model.isLoading)
                .accessibilityLabel("\(word.word)的词书操作")
            }

            if model.mutatingWordId == word.id {
                ProgressView().accessibilityLabel("正在更新\(word.word)")
            }
        }
    }

    private var searchSection: some View {
        Section {
            // 自建词书仍可查词和加词；默认收起操作区，让进入页面时先看到词条。
            DisclosureGroup("搜索并添加单词") {
                TextField("输入单词或词形", text: Binding(
                    get: { model.searchQuery }, set: model.updateSearchQuery
                ), prompt: Text("输入单词或词形").foregroundColor(palette.textSecondary.color))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .textFieldStyle(.plain)
                .foregroundStyle(palette.textPrimary.color)
                .padding(.horizontal, Tokens.Spacing.md)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .glassContentBackground(.embeddedSearch)
                .accessibilityLabel("搜索并添加单词")
                .onSubmit { Task { await model.search() } }
                Button("查找单词") { Task { await model.search() } }
                    .disabled(model.isSearching || WordbookInput.name(model.searchQuery) == nil)
                if model.isSearching { ProgressView("正在查词…") }
                if let message = model.searchError {
                    Text(message).foregroundStyle(palette.error.color)
                }
                if model.hasSearched && model.searchResults.isEmpty {
                    Text("没有找到匹配的单词，请检查拼写后再试。")
                        .foregroundStyle(palette.textSecondary.color)
                }
                ForEach(model.searchResults) { word in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        wordOpenButton(word)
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
        .listRowBackground(palette.card.color)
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
                Text(message).foregroundStyle(palette.error.color)
                Button("重试读取标签") { Task { await tags.refresh() } }
                    .disabled(tags.isLoading)
            } else if tags.hasLoaded && tags.tags.isEmpty {
                Text("暂无可用标签")
                    .foregroundStyle(palette.textSecondary.color)
            }
            if let message = model.tagError {
                Text(message).foregroundStyle(palette.error.color)
            }
        } header: {
            Text("标签")
        }
        .listRowBackground(palette.card.color)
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
            .foregroundStyle(selected ? palette.onPrimary.color : palette.textPrimary.color)
            .background(selected ? palette.accentText.color : palette.background.color, in: Capsule())
            // 胶囊外观紧凑，实际可点击高度仍达到 44pt；选中同时有勾选和 VoiceOver 状态。
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isMutating)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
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
                .listRowBackground(palette.card.color)
                Section("词书成员") {
                    if model.book.showsMembershipControls {
                        Text("展开“搜索并添加单词”可查词并加入本词书。单词旁的更多菜单可移出词书。")
                    } else {
                        Text("公共词书可浏览和选用；如需自行加词或移词，请新建词书。")
                    }
                    Text(WordbookInput.removalMessage)
                }
                .listRowBackground(palette.card.color)
            }
            .scrollContentBackground(.hidden)
            .background(palette.background.color)
            .foregroundStyle(palette.textPrimary.color)
            .navigationTitle("词书浏览说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingHelp = false }
                }
            }
        }
        .tint(palette.accentText.color)
    }
}

/// 普通字号将多行释义合并为紧凑摘要；辅助功能字号允许完整换行，完整原文始终留在详情页。
private struct WordbookWordRow: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: WordbookWord
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            if let formatted = WordbookPresentation.formattedPhonetic(word.phonetic) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        wordTitle
                        phonetic(formatted)
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        wordTitle
                        phonetic(formatted)
                    }
                }
            } else {
                wordTitle
            }
            Text(word.compactSummary)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                .foregroundStyle(palette.textSecondary.color)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Tokens.Spacing.xxs)
        .foregroundStyle(palette.textPrimary.color)
    }

    private var wordTitle: some View {
        Text(word.word)
            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
            // 常规词行把词头保持一行，完整长词留给详情；辅助大字号仍允许自然展开。
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.8)
    }

    private func phonetic(_ value: String) -> some View {
        Text(value)
            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
            .foregroundStyle(palette.textSecondary.color)
    }
}

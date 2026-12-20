import SwiftUI

/// 首页推入的完整词典页，复用首页 NavigationStack，系统自动显示返回按钮并支持侧滑返回。
/// 不嵌套导航栈，否则词典会成为新栈的根页面，无法沿原路径返回首页。
@MainActor
struct DictionaryView: View {
    let service: DictionaryService

    var body: some View {
        // 只有完整词典展示标签浏览；课文 sheet 直接使用下方 LookupView，流程保持不变。
        DictionaryLookupView(service: service, showsTagBrowsing: true, title: "查词")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// 可复用查词入口：外部只需传入选中的文本，不需要复制防抖、词形还原或网络逻辑。
/// 课文通过 initialQuery 传入单词，并固定 lessonSource，让详情收藏保留点词时的句子来源。
@MainActor
struct DictionaryLookupView: View {
    let service: DictionaryService
    let lessonSource: DictionaryLessonSource?
    let showsTagBrowsing: Bool
    // 按入口使用相应标题，保留课文弹层和词汇工具原有名称。
    let title: String
    @State private var query: String
    @State private var retry = 0
    /// 记录当前点选进入详情页的词条 ID，配合 iOS 16 的 navigationDestination(isPresented:) 推入详情页。
    /// 这样左侧词条区和右侧发音按钮可以并列在同一列表行里，互不抢占点击事件。
    @State private var selectedWordID: String?
    /// 记录正在播报的词条 ID，仅把对应行的发音图标切换为停止态。
    @State private var speakingWordID: String?
    @StateObject private var model: DictionarySearchModel
    /// 整个查词页共用一台发音播放器，避免连续点击多行时多个声音叠加播放。
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(service: DictionaryService, initialQuery: String = "", lessonSource: DictionaryLessonSource? = nil,
         showsTagBrowsing: Bool = false, title: String = "查词") {
        // 默认标题与 P2 原型统一为“查词”；如果外部入口有特殊标题需求，仍可通过 title 参数覆盖。
        self.title = title
        self.service = service
        self.lessonSource = lessonSource
        self.showsTagBrowsing = showsTagBrowsing
        _query = State(initialValue: initialQuery)
        _model = StateObject(wrappedValue: DictionarySearchModel(fetch: service.search))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: service))
    }

    var body: some View {
        List {
            // 搜索状态与搜索结果优先占据首屏；按标签浏览收拢到列表底部次要位置。
            switch model.phase {
            case .idle:
                Section {
                    AppStateView.empty(
                        symbol: "magnifyingglass",
                        title: "查单词",
                        message: "输入英文单词，查看释义和发音。",
                        inCard: false
                    )
                }
                .listRowBackground(Tokens.Colors.card)
            case .waiting, .loading:
                Section {
                    AppStateView.loading(message: "正在查词…", inCard: false)
                }
                .listRowBackground(Tokens.Colors.card)
            case .empty:
                Section {
                    AppStateView.empty(
                        symbol: "text.magnifyingglass",
                        title: "没有找到符合条件的词条",
                        message: "请检查拼写，或稍后重试。",
                        actionTitle: "重新查询",
                        inCard: false
                    ) {
                        retry += 1
                    }
                    .accessibilityIdentifier("dictionary.empty")
                }
                .listRowBackground(Tokens.Colors.card)
            case .failed:
                Section {
                    AppStateView.error(
                        title: "查词失败",
                        message: "查词失败，请检查网络后重试。",
                        actionTitle: "重试",
                        inCard: false
                    ) {
                        retry += 1
                    }
                    .accessibilityIdentifier("dictionary.error")
                }
                .listRowBackground(Tokens.Colors.card)
            case .results:
                // 与原型一致：结果区带“搜索结果”分节标题，并在每行右侧提供独立的 44×44 发音按钮。
                Section {
                    if let notice = pronunciation.notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                    ForEach(model.results) { word in
                        resultRow(word)
                    }
                } header: {
                    Text("搜索结果")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
                .listRowBackground(Tokens.Colors.card)
            }

            // 按标签浏览词库收拢到查词页底部次要区域，保留旧入口但不抢占搜索首屏。
            if showsTagBrowsing {
                Section {
                    NavigationLink {
                        DictionaryTagsView(service: service)
                    } label: {
                        Label("按标签浏览词库", systemImage: "tag")
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .accessibilityIdentifier("dictionary.browseTags")
                } header: {
                    Text("分类浏览")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
                .listRowBackground(Tokens.Colors.card)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        // 同时保留可定制的 title 参数与 P2 要求的小标题样式（.inline），避免标题栏过高挤占搜索区。
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            searchBar
        }
        .navigationDestination(isPresented: Binding(
            get: { selectedWordID != nil },
            set: { if !$0 { selectedWordID = nil } }
        )) {
            if let wordID = selectedWordID {
                DictionaryWordDetailView(wordID: wordID, service: service, lessonSource: lessonSource)
            }
        }
        // 输入与显式重试都是任务身份的一部分，系统在身份改变时先取消旧任务。
        .task(id: SearchIdentity(query: query, retry: retry)) { await model.search(query) }
        .onDisappear {
            model.cancel()
            pronunciation.stop()
            speakingWordID = nil
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                pronunciation.stop()
                speakingWordID = nil
            }
        }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in
            pronunciation.stop()
            speakingWordID = nil
        }
        .onChange(of: pronunciation.isBusy) { busy in
            if !busy { speakingWordID = nil }
        }
    }

    /// 顶部单行圆角搜索栏：左放大镜 + 输入框 + 非空时右侧一键清空按钮，配色严格采用 Speaker 令牌。
    private var searchBar: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Tokens.Colors.textTertiary)
                .accessibilityHidden(true)

            TextField("输入英文单词", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .accessibilityLabel("搜索英文单词")
                .accessibilityIdentifier("dictionary.query")

            if !query.isEmpty {
                Button {
                    query = ""
                    pronunciation.stop()
                    speakingWordID = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
                .accessibilityIdentifier("dictionary.clear")
            }
        }
        .padding(.leading, Tokens.Spacing.sm)
        .padding(.trailing, query.isEmpty ? Tokens.Spacing.sm : Tokens.Spacing.xxs)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.Radius.button)
                .stroke(Tokens.Colors.border, lineWidth: 1)
        )
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.vertical, Tokens.Spacing.xs)
        .background(Tokens.Colors.background)
    }

    /// 单条查词结果行：左侧整块文字跳转详情页，右侧 44×44 图标按钮独立播报/停止发音。
    /// SwiftUI List 中同一行并列两个 Button 时，必须显式声明 .buttonStyle(.borderless) 才能分别触发。
    @ViewBuilder
    private func resultRow(_ word: DictionaryWord) -> some View {
        let isSpeaking = speakingWordID == word.id && pronunciation.isBusy
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    resultLinkButton(word)
                    resultPronunciationButton(word, isSpeaking: isSpeaking)
                }
            } else {
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    resultLinkButton(word)
                    resultPronunciationButton(word, isSpeaking: isSpeaking)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: Tokens.Spacing.xs, leading: Tokens.Spacing.md,
                                  bottom: Tokens.Spacing.xs, trailing: Tokens.Spacing.xs))
    }

    private func resultLinkButton(_ word: DictionaryWord) -> some View {
        Button {
            pronunciation.stop()
            speakingWordID = nil
            selectedWordID = word.id
        } label: {
            DictionaryResultRow(word: word)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityHint("查看单词详情")
        .accessibilityIdentifier("dictionary.result.\(word.id)")
    }

    private func resultPronunciationButton(_ word: DictionaryWord, isSpeaking: Bool) -> some View {
        Button {
            if isSpeaking {
                pronunciation.stop()
                speakingWordID = nil
            } else {
                speakingWordID = word.id
                pronunciation.play(word: word, accent: session.readingPreferences.pronunciationAccent)
            }
        } label: {
            Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                .font(.body)
                .foregroundStyle(Tokens.Colors.primary)
                .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isSpeaking ? "停止朗读 \(word.word)" : "朗读 \(word.word)")
        .accessibilityHint("按照当前发音偏好朗读这个单词")
        .accessibilityIdentifier("dictionary.result.pronunciation.\(word.id)")
    }

    private struct SearchIdentity: Equatable {
        let query: String
        let retry: Int
    }
}

/// 搜索结果组件只展示服务端返回的词头；有道缓存命中仍然显示来源。
/// 常规字号下词头与音标同行排布，长词或辅助大字号自动折行，避免截断。
struct DictionaryResultRow: View {
    let word: DictionaryWord

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            if let phonetic = DictionaryText.readable(word.phonetic) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        Text(word.word)
                            .font(.headline)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .fixedSize()
                        Text(phonetic)
                            .font(.subheadline)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(word.word)
                            .font(.headline)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                        Text(phonetic)
                            .font(.subheadline)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
            } else {
                Text(word.word)
                    .font(.headline)
                    .foregroundStyle(Tokens.Colors.textPrimary)
            }

            Text(word.summary)
                .font(.subheadline)
                .lineLimit(2)
                .foregroundStyle(Tokens.Colors.textTertiary)

            if word.isYoudao {
                Text("来源：有道词典")
                    .font(.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }
        }
        .padding(.vertical, Tokens.Spacing.xxs)
    }
}

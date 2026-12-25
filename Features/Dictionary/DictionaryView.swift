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
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    /// 查词页内部二级跳转目的：统一管理「单词详情」与「快捷标签浏览」，
    /// 避免在 iOS 16 上同级叠加多个 `navigationDestination(isPresented:)` 造成跳转冲突。
    private enum LookupDestination: Equatable {
        case wordDetail(String)
        case browseTag(String)
    }

    let service: DictionaryService
    let lessonSource: DictionaryLessonSource?
    let showsTagBrowsing: Bool
    // 按入口使用相应标题，保留课文弹层和词汇工具原有名称。
    let title: String
    @State private var query: String
    @State private var retry = 0
    /// 记录当前点选进入的二级页（单词详情或快捷标签词库），配合单一 navigationDestination 推入，
    /// 让列表行内的词条区、发音按钮与快捷标签胶囊互不抢占点击事件。
    @State private var activeDestination: LookupDestination?
    /// 记录正在播报的词条 ID，仅把对应行的发音图标切换为停止态。
    @State private var speakingWordID: String?
    @StateObject private var model: DictionarySearchModel
    /// 分类浏览快捷标签预览模型：复用 DictionaryTagsModel，接口失败时静默降级不弹错误横幅。
    @StateObject private var tagsModel: DictionaryTagsModel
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
        _tagsModel = StateObject(wrappedValue: DictionaryTagsModel(fetch: service.tags))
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
                .listRowBackground(palette.card.color)
            case .waiting, .loading:
                Section {
                    AppStateView.loading(message: "正在查词…", inCard: false)
                }
                .listRowBackground(palette.card.color)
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
                .listRowBackground(palette.card.color)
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
                .listRowBackground(palette.card.color)
            case .results:
                // 与原型一致：结果区带“搜索结果”分节标题，并在每行右侧提供独立的 44×44 发音按钮。
                Section {
                    if let notice = pronunciation.notice {
                        Text(notice)
                            .font(.footnote)
                            .foregroundStyle(palette.textSecondary.color)
                    }
                    ForEach(model.results) { word in
                        resultRow(word)
                    }
                } header: {
                    Text("搜索结果")
                        .foregroundStyle(palette.textSecondary.color)
                }
                .listRowBackground(palette.card.color)
            }

            // 按标签浏览词库收拢到查词页底部次要区域，升级为全站统一图标卡片入口 + 快捷热门标签胶囊网格，
            // 既保留完整标签目录入口，又让空态或少结果态不再空旷孤立。
            if showsTagBrowsing {
                Section {
                    NavigationLink {
                        DictionaryTagsView(service: service)
                    } label: {
                        HStack(spacing: Tokens.Spacing.sm) {
                            Image(systemName: "tag")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(palette.accentText.color)
                                .frame(width: 40, height: 40)
                                .background(
                                    palette.surfaceBlue.color,
                                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                                )
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("按标签浏览词库")
                                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                                    .foregroundStyle(palette.textPrimary.color)
                                Text("按四六级、雅思、托福、考研等标签浏览")
                                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                    .foregroundStyle(palette.textSecondary.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, Tokens.Spacing.xxs)
                        .frame(minHeight: 53)
                    }
                    .accessibilityIdentifier("dictionary.browseTags")

                    // 静默加载到词库标签后，在主入口下方展示前 6 个高频标签胶囊；
                    // 严格保留服务端原始 tag 文案，不私自改写标签名，点击直达对应词库列表。
                    if !tagsModel.tags.isEmpty {
                        quickTagsGrid(Array(tagsModel.tags.prefix(6)))
                            .listRowInsets(EdgeInsets(top: Tokens.Spacing.sm, leading: Tokens.Spacing.md,
                                                      bottom: Tokens.Spacing.sm, trailing: Tokens.Spacing.md))
                    }
                } header: {
                    Text("分类浏览")
                        .foregroundStyle(palette.textSecondary.color)
                } footer: {
                    // 底部预留清晰呼吸边距，防止滑到底部时分类卡片紧贴底部 Tab 栏。
                    Color.clear.frame(height: Tokens.Spacing.md)
                }
                .listRowBackground(palette.card.color)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .appPageCanvas()
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        // 同时保留可定制的 title 参数与 P2 要求的小标题样式（.inline），避免标题栏过高挤占搜索区。
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .top, spacing: 0) {
            searchBar
        }
        .navigationDestination(isPresented: Binding(
            get: { activeDestination != nil },
            set: { if !$0 { activeDestination = nil } }
        )) {
            if let destination = activeDestination {
                switch destination {
                case .wordDetail(let wordID):
                    DictionaryWordDetailView(wordID: wordID, service: service, lessonSource: lessonSource)
                case .browseTag(let tag):
                    DictionaryBrowseView(tag: tag, service: service)
                }
            }
        }
        // 输入与显式重试都是任务身份的一部分，系统在身份改变时先取消旧任务。
        .task(id: SearchIdentity(query: query, retry: retry)) { await model.search(query) }
        // 仅在启用分类浏览时静默拉取标签目录，若服务端未配置或单测未 mock 该接口则静默降级不弹窗。
        .task(id: showsTagBrowsing) {
            if showsTagBrowsing {
                await tagsModel.loadIfNeeded()
            }
        }
        .onDisappear {
            model.cancel()
            tagsModel.cancel()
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
                .foregroundStyle(palette.textSecondary.color)
                .accessibilityHidden(true)

            TextField("输入英文单词", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(palette.textPrimary.color)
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
                        .foregroundStyle(palette.textSecondary.color)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
                .accessibilityIdentifier("dictionary.clear")
            }
        }
        .padding(.leading, Tokens.Spacing.sm)
        .padding(.trailing, query.isEmpty ? Tokens.Spacing.sm : Tokens.Spacing.xxs)
        .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.Radius.button)
                .stroke(palette.border.color, lineWidth: 1)
        )
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.vertical, Tokens.Spacing.xs)
        .background(palette.background.color)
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
            activeDestination = .wordDetail(word.id)
        } label: {
            DictionaryResultRow(word: word)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityHint("查看单词详情")
        .accessibilityIdentifier("dictionary.result.\(word.id)")
    }

    /// 快捷词库标签胶囊网格（常规 2 列，辅助大字号自动折成单列防截断）：
    /// 列表行内使用 `.buttonStyle(.borderless)` 保证每个胶囊按钮独立响应点击并直达对应标签词库。
    private func quickTagsGrid(_ tags: [DictionaryTag]) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(minimum: 0), spacing: Tokens.Spacing.xs),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
        )
        return LazyVGrid(columns: columns, spacing: Tokens.Spacing.xs) {
            ForEach(tags) { item in
                Button {
                    pronunciation.stop()
                    speakingWordID = nil
                    activeDestination = .browseTag(item.tag)
                } label: {
                    HStack(spacing: Tokens.Spacing.xs) {
                        Text(item.tag)
                            .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .semibold)
                            .foregroundStyle(palette.accentText.color)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: Tokens.Spacing.xxs)
                        Text("\(item.wordCount) 词")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary.color)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, Tokens.Spacing.sm)
                    .padding(.vertical, Tokens.Spacing.xs)
                    .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize, alignment: .leading)
                    .background(
                        palette.surfaceBlue.color,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("浏览 \(item.tag) 标签，共 \(item.wordCount) 词")
                .accessibilityIdentifier("dictionary.quickTag.\(item.tag)")
            }
        }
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
                .foregroundStyle(palette.accentText.color)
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
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: DictionaryWord

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            if let phonetic = DictionaryText.readable(word.phonetic) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        Text(word.word)
                            .font(.headline)
                            .foregroundStyle(palette.textPrimary.color)
                            .fixedSize()
                        Text(phonetic)
                            .font(.subheadline)
                            .foregroundStyle(palette.textSecondary.color)
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(word.word)
                            .font(.headline)
                            .foregroundStyle(palette.textPrimary.color)
                        Text(phonetic)
                            .font(.subheadline)
                            .foregroundStyle(palette.textSecondary.color)
                    }
                }
            } else {
                Text(word.word)
                    .font(.headline)
                    .foregroundStyle(palette.textPrimary.color)
            }

            Text(word.summary)
                .font(.subheadline)
                .lineLimit(2)
                .foregroundStyle(palette.textSecondary.color)

            if word.isYoudao {
                Text("来源：有道词典")
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary.color)
            }
        }
        .padding(.vertical, Tokens.Spacing.xxs)
    }
}

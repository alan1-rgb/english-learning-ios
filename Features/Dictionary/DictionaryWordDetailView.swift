import SwiftUI

/// 已知词条 ID 的复用入口；课文/闪卡以后可直接导航到此页，或复用下方纯展示组件。
@MainActor
struct DictionaryWordDetailView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let wordID: String
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model: DictionaryDetailModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    // 页面共用一份 AI 能力与结果状态；服务继续绑定词典当前的登录会话。
    @StateObject private var examples: ExamplesModel
    // 每个词条持有独立收藏状态；同一个词在不同课文出现时，不混用句子来源。
    @StateObject private var collection: DictionaryCollectionModel
    // 共享词条与个人状态分开加载，状态失败不能挡住查阅释义。
    @StateObject private var notebookState: DictionaryNotebookStateModel
    @State private var retry = 0

    init(wordID: String, service: DictionaryService, lessonSource: DictionaryLessonSource? = nil) {
        self.wordID = wordID
        _model = StateObject(wrappedValue: DictionaryDetailModel(fetch: service.word))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: service))
        _examples = StateObject(wrappedValue: ExamplesModel(service: ExamplesService(client: service.client)))
        _collection = StateObject(wrappedValue: DictionaryCollectionModel(wordID: wordID, service: service, source: lessonSource))
        // 来源仍固定在进入详情时，紧凑收藏按钮不会丢失原有的课文句子关联。
        _notebookState = StateObject(wrappedValue: DictionaryNotebookStateModel(wordID: wordID, service: service, source: lessonSource))
    }

    var body: some View {
        // 按原型组织单词详情：首屏主卡（词头 + 可点音标发音 + 中文核心释义）、
        // 卡外分节“英文释义”、“例句”、默认折叠“词形变化”与“词条信息与更多设置”、底部全宽“标记为已掌握”次按钮。
        ScrollView {
            // 区块间距由 16pt 收敛至 12pt（Tokens.Spacing.sm），配合顶部 8pt 边距共释放约 28pt 高度，
            // 让常规词条与底部「标记为已掌握」按钮舒适落在底栏上方，不再紧贴 Tab 栏。
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                if let word = model.word {
                    WordDetailPrimaryCard(
                        word: word,
                        isSpeaking: pronunciation.isBusy,
                        onPronounce: { togglePronunciation(word) }
                    )

                    detailFeedback

                    if !word.definitionLines.isEmpty {
                        WordDetailSection(title: "英文释义") {
                            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                                ForEach(Array(word.definitionLines.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                            }
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(palette.textPrimary.color)
                        }
                    }

                    // 按原型把例句上移至英文释义下方，复用既有的 AI 例句能力检查与朗读互斥逻辑。
                    WordDetailSection(title: "例句") {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            ExamplesCapabilityView(model: examples)
                            ExamplesEntryView(
                                model: examples,
                                target: .word(id: word.id),
                                onWillOpen: pronunciation.stop,
                                onWillRead: pronunciation.stop
                            )
                        }
                    }

                    // 词形变化默认折叠，点击展开后展示已解析词形和原始词形数据，不丢失任何信息。
                    if let exchange = DictionaryText.readable(word.exchange) {
                        WordDetailFormsCard(forms: word.forms, rawExchange: exchange)
                    }

                    // 词条元数据、口音切换与加入词书收拢在默认折叠卡片中，保持首屏简洁且不删旧功能。
                    WordDetailMoreCard(
                        metadata: word.metadata,
                        preferences: session.readingPreferences,
                        collection: collection,
                        onAccentChange: pronunciation.stop
                    )

                    // 底部全宽次按钮：沿用后端已掌握单向写入协议（已掌握后禁用，防止重复写入）。
                    Button {
                        Task { await notebookState.markMastered() }
                    } label: {
                        Label(
                            notebookState.mastered ? "已掌握" : "标记为已掌握",
                            systemImage: notebookState.mastered ? "checkmark.circle.fill" : "checkmark"
                        )
                    }
                    .buttonStyle(.appSecondary)
                    .disabled(!notebookState.hasLoaded || notebookState.isBusy || notebookState.mastered)
                    .accessibilityLabel(notebookState.mastered ? "已掌握" : "标记为已掌握")
                    .accessibilityHint("将这个单词移至已掌握")
                    .accessibilityValue(notebookState.hasLoaded ? (notebookState.mastered ? "已掌握" : "未掌握") : "状态未读取")
                    .uiLayoutMeasured("dictionary.master")
                } else if let message = model.errorMessage {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        Text(message)
                            .foregroundStyle(palette.error.color)
                        Button("重试加载") { retry += 1 }
                            .buttonStyle(.appSecondary)
                    }
                    .glassCard()
                } else {
                    ProgressView("正在读取词条…")
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, Tokens.Spacing.xl)
                }
            }
            // 顶部收紧至 8pt（与设置页/生词本/配对页统一），底部增至 32pt（Tokens.Spacing.xxl），
            // 保证滚到底部时「标记为已掌握」按钮与下方 Tab 栏之间有清晰呼吸区。
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.xxl)
            .uiLayoutMeasured("dictionary.detail.content")
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .navigationTitle("单词详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 按原型将收藏书签按钮移至导航栏右上角，继续复用真实账号收藏状态与课文来源透传。
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await notebookState.toggleFavorite() }
                } label: {
                    Image(systemName: notebookState.favorite ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(palette.accentText.color)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                        .contentShape(Rectangle())
                }
                .disabled(!notebookState.hasLoaded || notebookState.isBusy)
                .accessibilityLabel(notebookState.favorite ? "取消收藏" : "添加收藏")
                .accessibilityHint("更新这个单词的生词本收藏")
                .accessibilityValue(notebookState.hasLoaded ? (notebookState.favorite ? "已收藏" : "未收藏") : "状态未读取")
                .accessibilityIdentifier("dictionary.favorite")
            }
        }
        .task(id: DetailIdentity(id: wordID, retry: retry)) {
            pronunciation.stop()
            await model.load(id: wordID)
        }
        .task(id: wordID) { await examples.refreshCapability() }
        .task(id: wordID) { await notebookState.load() }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
        .onDisappear {
            // 退出详情、切 Tab 或移除登录视图时，取消网络并释放音频，不在后台继续朗读。
            model.cancel()
            pronunciation.stop()
            examples.deactivate()
        }
        .onChange(of: pronunciation.isBusy) { busy in
            // 真人发音与例句 TTS 不能同时占用扬声器；反向互斥由入口的 onWillRead 完成。
            if busy { examples.reading.stop() }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                pronunciation.stop()
                examples.reading.stop()
            }
        }
    }

    private func togglePronunciation(_ word: DictionaryWord) {
        if pronunciation.isBusy {
            pronunciation.stop()
        } else {
            pronunciation.play(word: word, accent: session.readingPreferences.pronunciationAccent)
        }
    }

    @ViewBuilder private var detailFeedback: some View {
        // 反馈只在需要时占高度；状态加载失败时继续显示词义，并提供明确的人工重试。
        if notebookState.isBusy || notebookState.errorMessage != nil || notebookState.notice != nil || pronunciation.notice != nil {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                if notebookState.isBusy { ProgressView("正在更新单词状态…") }
                if let message = notebookState.errorMessage {
                    Text(message).font(.footnote).foregroundStyle(palette.error.color)
                    Button("刷新单词状态") { Task { await notebookState.load() } }
                        .disabled(notebookState.isBusy)
                }
                if let notice = notebookState.notice {
                    Text(notice).font(.footnote).foregroundStyle(palette.accentText.color)
                }
                if let notice = pronunciation.notice {
                    Text(notice).font(.footnote).foregroundStyle(palette.textSecondary.color)
                }
            }
        }
    }

    private struct DetailIdentity: Equatable {
        let id: String
        let retry: Int
    }
}

/// 单词详情首屏主卡：合并大号词头、整行可点音标发音按钮与中文核心释义，对齐原型首屏层次。
struct WordDetailPrimaryCard: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: DictionaryWord
    let isSpeaking: Bool
    let onPronounce: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(word.word)
                .designFont(Tokens.Typography.headlineMedium.size, relativeTo: .largeTitle, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            // 整行可点音标发音按钮：保证最小 44pt 触控高度；即使词条无音标，也保留“朗读发音”可点入口。
            Button(action: onPronounce) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(formattedPhonetic ?? "朗读发音")
                        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .medium)
                        .multilineTextAlignment(.leading)
                    Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(palette.accentText.color)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSpeaking ? "停止发音" : "朗读 \(word.word)")
            .accessibilityHint("按照当前发音偏好朗读这个单词")
            .accessibilityIdentifier("dictionary.pronunciation")

            if word.isYoudao {
                Text("来源：有道词典")
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary.color)
            }

            AppHairline()
                .frame(height: 1)
                .padding(.vertical, Tokens.Spacing.xxs)

            // 中文核心释义直接融入首屏主卡，不再拆成独立卡片。
            if word.translationLines.isEmpty {
                Text("暂无中文释义")
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                    .foregroundStyle(palette.textSecondary.color)
            } else {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    ForEach(Array(word.translationLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                            .foregroundStyle(palette.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
        .accessibilityIdentifier("word.detail.primaryCard")
    }

    /// 如果后端返回的音标没有自带斜杠或中括号，补齐成 `/phonetic/` 形式，贴合原型样式。
    private var formattedPhonetic: String? {
        guard let raw = DictionaryText.readable(word.phonetic) else { return nil }
        if raw.hasPrefix("/") || raw.hasPrefix("[") {
            return raw
        }
        return "/\(raw)/"
    }
}

/// 卡外小标题 + Speaker 圆角卡片的分节容器，对应原型里的英文释义、例句区块。
struct WordDetailSection<Content: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(title)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                .foregroundStyle(palette.textSecondary.color)
                .padding(.horizontal, Tokens.Spacing.xxs)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard()
        }
    }
}

extension Binding where Value == Bool {
    /// 只把这个绑定交给详情卡的外层开关。读取时始终问原来的 @State，
    /// 连点反向时直接改目标，不另存展开进度，也不等上一段动画结束再写回。
    func wordDetailExpansion(reduceMotion: Bool) -> Binding<Bool> {
        Binding(get: { wrappedValue }, set: { expanded, transaction in
            // 重复写同一状态不算开合，也不启动新事务。
            guard expanded != wrappedValue else { return }
            // 替换控件这次写入携带的动画，而不是在它外面再套一层动画。
            // 先尊重上游禁动；显式选定动画后再锁住事务，防止隐式动画覆盖它。
            var update = transaction
            update.animation = AppMotionPolicy.resolvedAnimation(
                Tokens.Motion.cardExpand, reduceMotion: reduceMotion || transaction.disablesAnimations
            )
            update.disablesAnimations = true
            self.transaction(update).wrappedValue = expanded
        })
    }
}

/// 词典和生词详情共用原生折叠控件，标题的点击和辅助功能仍由系统处理。
/// 每张卡的开关由调用方持有；内层展开、异步补字和字号变化都不会写外层绑定。
struct WordDetailDisclosureCard<Content: View>: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: LocalizedStringKey
    @Binding var isExpanded: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        DisclosureGroup(title, isExpanded: $isExpanded.wordDetailExpansion(reduceMotion: reduceMotion)) {
            content().padding(.top, Tokens.Spacing.xs)
        }
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
        .foregroundStyle(palette.textPrimary.color)
        // 标题留在上方，正文向下撑开同一张卡。背景、边光共用布局尺寸和一次内距，
        // 不单独缩放文字或给背景再挂动画，收起时也不需要延迟移除另一层背景。
        .glassCard()
    }
}

/// 词形变化折叠卡片：按原型默认收起，展开后显示结构化词形及原始词形数据。
struct WordDetailFormsCard: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let forms: [DictionaryWordForm]
    let rawExchange: String
    @State private var isExpanded = false

    var body: some View {
        WordDetailDisclosureCard(title: "词形变化", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                ForEach(Array(forms.enumerated()), id: \.offset) { _, form in
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        Text(form.title)
                            .font(.caption)
                            .foregroundStyle(palette.textSecondary.color)
                        Text(form.values.joined(separator: "、"))
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(palette.textPrimary.color)
                            .textSelection(.enabled)
                    }
                }
                // 未知编码不乱猜，仍提供原始数据展开供核对。
                DisclosureGroup("原始词形数据") {
                    Text(rawExchange)
                        .font(.footnote)
                        .foregroundStyle(palette.textSecondary.color)
                        .textSelection(.enabled)
                }
                .font(.footnote)
            }
        }
        .accessibilityIdentifier("word.detail.forms")
    }
}

/// 词条元数据、口音设置与加入词书统一收拢在默认折叠卡片中，避免干扰首屏阅读，同时保留全部功能。
@MainActor
private struct WordDetailMoreCard: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let metadata: [DictionaryField]
    @ObservedObject var preferences: TTSReadingPreferences
    @ObservedObject var collection: DictionaryCollectionModel
    let onAccentChange: () -> Void
    @State private var isExpanded = false

    var body: some View {
        WordDetailDisclosureCard(title: "词条信息与更多设置", isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    ForEach(metadata) { field in
                        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                            Text(field.title)
                                .font(.caption)
                                .foregroundStyle(palette.textSecondary.color)
                            Text(field.value)
                                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                                .foregroundStyle(palette.textPrimary.color)
                                .textSelection(.enabled)
                        }
                    }
                }
                AppHairline()
                    .frame(height: 1)
                DictionaryDetailAccentPicker(preferences: preferences, onChange: onAccentChange)
                DictionaryCollectionView(model: collection, showsSourceFavorite: false)
            }
        }
        .accessibilityIdentifier("word.detail.more")
    }
}

/// 偏好是独立 ObservableObject；选择器直接持有它，切换口音时及时停止上一段发音。
private struct DictionaryDetailAccentPicker: View {
    @ObservedObject var preferences: TTSReadingPreferences
    let onChange: () -> Void

    var body: some View {
        Picker("发音口音", selection: $preferences.pronunciationAccent) {
            ForEach(DictionaryAccent.allCases) { accent in Text(accent.title).tag(accent) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("dictionary.accent")
        .onChange(of: preferences.pronunciationAccent) { _ in onChange() }
    }
}

/// 两种详情共用大单词与紧凑图标行。小屏放不下音标时再折行，不压缩按钮触摸区域。
struct CompactWordDetailHeader<Controls: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: String
    let phonetic: String?
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(word)
                .designFont(Tokens.Typography.headlineLarge.size, relativeTo: .largeTitle, weight: .semibold)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Tokens.Spacing.xxs) {
                    phoneticText.fixedSize()
                    Spacer(minLength: 0)
                    HStack(spacing: 0) { controls() }
                }
                VStack(alignment: .leading, spacing: 0) {
                    phoneticText
                    HStack(spacing: 0) { controls() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Tokens.Spacing.sm)
        .glassContentBackground(.card)
    }

    private var phoneticText: some View {
        Text(DictionaryText.readable(phonetic) ?? "暂无音标")
            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
            .foregroundStyle(palette.textSecondary.color)
            .textSelection(.enabled)
    }
}

/// 文本区块不采用 List 的默认最小行高；4 点内容间距兼顾紧凑和 Dynamic Type 自然换行。
struct CompactWordDetailBlock<Content: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(palette.textSecondary.color)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Tokens.Spacing.sm)
        .glassContentBackground(.card)
    }
}

/// 释义和词形展示不依赖会话或网络；生词本与词典同时使用同一套紧凑区块。
struct DictionaryWordContent: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: DictionaryWord

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            CompactWordDetailBlock(title: "中文释义") {
                if word.translationLines.isEmpty {
                    Text("暂无中文释义").foregroundStyle(palette.textSecondary.color)
                } else {
                    lines(word.translationLines)
                }
            }
            if !word.definitionLines.isEmpty {
                CompactWordDetailBlock(title: "英文释义") { lines(word.definitionLines) }
            }
            if let exchange = DictionaryText.readable(word.exchange) {
                CompactWordDetailBlock(title: "词形变化") {
                    ForEach(Array(word.forms.enumerated()), id: \.offset) { _, form in
                        // 标签与变化形式同行；多行内容自然长高，不用固定高度裁切长词。
                        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                            Text(form.title).font(.caption).foregroundStyle(palette.textSecondary.color)
                            Text(form.values.joined(separator: "、")).textSelection(.enabled)
                        }
                    }
                    // 未知编码不被猜成某种词形；完整原文仍可展开查看，避免新字段被静默隐藏。
                    DisclosureGroup("原始词形数据") { Text(exchange).font(.footnote).textSelection(.enabled) }
                }
            }
            CompactWordDetailBlock(title: "词条信息") {
                ForEach(word.metadata) { field in
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                        Text(field.title).font(.caption).foregroundStyle(palette.textSecondary.color)
                        Text(field.value).textSelection(.enabled)
                    }
                }
            }
        }
        // 用正文小字号降低常规行高，仍以系统样式缩放，辅助字号不受固定高度限制。
        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
        .foregroundStyle(palette.textPrimary.color)
    }

    private func lines(_ values: [String]) -> some View {
        // 用序号做身份，相同的两行释义也能保留；使用字符串本身会让 SwiftUI 的 ID 冲突。
        ForEach(Array(values.enumerated()), id: \.offset) { _, line in
            Text(line).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

/// 词典详情与笔记本闪卡共用发音控件，口音偏好和真人失败后的提示保持一致。
@MainActor
struct DictionaryPronunciationControls: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: DictionaryWord
    @ObservedObject var model: DictionaryPronunciationModel
    @ObservedObject var preferences: TTSReadingPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Picker("发音口音", selection: $preferences.pronunciationAccent) {
                ForEach(DictionaryAccent.allCases) { accent in Text(accent.title).tag(accent) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("dictionary.accent")
            Button {
                if model.isBusy { model.stop() }
                else { model.play(word: word, accent: preferences.pronunciationAccent) }
            } label: {
                HStack {
                    if model.isBusy && !model.isPlaying { ProgressView() }
                    Label(model.isBusy ? "停止发音" : "播放发音", systemImage: model.isBusy ? "stop.fill" : "speaker.wave.2.fill")
                }
            }
            .accessibilityIdentifier("dictionary.pronunciation")
            if let notice = model.notice {
                // 使用第三级文字色保证浅色背景下的提示文案可读性（textSecondary 在浅色模式下偏淡）。
                Text(notice).font(.footnote).foregroundStyle(palette.textSecondary.color)
            }
        }
        .onChange(of: preferences.pronunciationAccent) { _ in
            // 切换只影响下一次点击，先停止旧口音，防止旧请求晚到后仍播放之前的声音。
            model.stop()
        }
    }
}

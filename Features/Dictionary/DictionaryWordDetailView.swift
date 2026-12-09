import SwiftUI

/// 已知词条 ID 的复用入口；课文/闪卡以后可直接导航到此页，或复用下方纯展示组件。
@MainActor
struct DictionaryWordDetailView: View {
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
        // 用间距明确的区块代替系统分组 List，释义不再为每一行预留 44 点点击高度。
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                if let word = model.word {
                    CompactWordDetailHeader(word: word.word, phonetic: word.phonetic) {
                        pronunciationButton(word)
                        notebookButtons
                    }
                    if word.isYoudao {
                        Text("来源：有道词典").font(.caption).foregroundStyle(Tokens.Colors.textTertiary)
                    }
                    detailFeedback
                    DictionaryWordContent(word: word)
                    CompactWordDetailBlock(title: "更多操作") {
                        // 低频选项折叠显示；课文来源收藏统一由词头按钮处理，避免重复状态。
                        DisclosureGroup("发音与词书设置") {
                            // 直接观察嵌套偏好对象，避免仅观察 AuthSession 时漏掉口音变化。
                            DictionaryDetailAccentPicker(preferences: session.readingPreferences, onChange: pronunciation.stop)
                            DictionaryCollectionView(model: collection, showsSourceFavorite: false)
                        }
                    }
                    CompactWordDetailBlock(title: "AI 例句") {
                        ExamplesCapabilityView(model: examples)
                        ExamplesEntryView(model: examples, target: .word(id: word.id),
                                          onWillOpen: pronunciation.stop, onWillRead: pronunciation.stop)
                    }
                } else if let message = model.errorMessage {
                    Text(message).foregroundStyle(Tokens.Colors.error)
                    Button("重试加载") { retry += 1 }
                } else {
                    ProgressView("正在读取词条…")
                }
            }
            .padding(Tokens.Spacing.md)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .navigationTitle("词条详情")
        .navigationBarTitleDisplayMode(.inline)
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

    // 图标只压缩可见内容，仍复用 44 × 44 点点击区域，并保留加载/停止发音语义。
    private func pronunciationButton(_ word: DictionaryWord) -> some View {
        NotebookIconButton(
            symbol: pronunciation.isBusy ? "stop.fill" : "speaker.wave.2.fill",
            label: pronunciation.isBusy ? "停止发音" : "朗读 \(word.word)",
            hint: "按照当前发音偏好朗读这个单词", identifier: "dictionary.pronunciation"
        ) {
            if pronunciation.isBusy { pronunciation.stop() }
            else { pronunciation.play(word: word, accent: session.readingPreferences.pronunciationAccent) }
        }
    }

    private var notebookButtons: some View {
        HStack(spacing: 0) {
            NotebookIconButton(
                symbol: notebookState.favorite ? "bookmark.fill" : "bookmark",
                label: notebookState.favorite ? "取消收藏" : "添加收藏", hint: "更新这个单词的生词本收藏",
                identifier: "dictionary.favorite"
            ) { Task { await notebookState.toggleFavorite() } }
            .disabled(!notebookState.hasLoaded || notebookState.isBusy)
            .accessibilityValue(notebookState.hasLoaded ? (notebookState.favorite ? "已收藏" : "未收藏") : "状态未读取")
            NotebookIconButton(
                symbol: notebookState.mastered ? "checkmark.circle.fill" : "checkmark",
                label: notebookState.mastered ? "已掌握" : "标记掌握", hint: "将这个单词移至已掌握",
                identifier: "dictionary.master"
            ) { Task { await notebookState.markMastered() } }
            .disabled(!notebookState.hasLoaded || notebookState.isBusy || notebookState.mastered)
            .accessibilityValue(notebookState.hasLoaded ? (notebookState.mastered ? "已掌握" : "未掌握") : "状态未读取")
        }
    }

    @ViewBuilder private var detailFeedback: some View {
        // 反馈只在需要时占高度；状态加载失败时继续显示词义，并提供明确的人工重试。
        if notebookState.isBusy { ProgressView("正在更新单词状态…") }
        if let message = notebookState.errorMessage {
            Text(message).font(.footnote).foregroundStyle(Tokens.Colors.error)
            Button("刷新单词状态") { Task { await notebookState.load() } }
                .disabled(notebookState.isBusy)
        }
        if let notice = notebookState.notice {
            Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.primary)
        }
        if let notice = pronunciation.notice {
            Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textTertiary)
        }
    }

    private struct DetailIdentity: Equatable {
        let id: String
        let retry: Int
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
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }

    private var phoneticText: some View {
        Text(DictionaryText.readable(phonetic) ?? "暂无音标")
            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
            .foregroundStyle(Tokens.Colors.textTertiary)
            .textSelection(.enabled)
    }
}

/// 文本区块不采用 List 的默认最小行高；4 点内容间距兼顾紧凑和 Dynamic Type 自然换行。
struct CompactWordDetailBlock<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Tokens.Colors.textTertiary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Tokens.Spacing.sm)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }
}

/// 释义和词形展示不依赖会话或网络；生词本与词典同时使用同一套紧凑区块。
struct DictionaryWordContent: View {
    let word: DictionaryWord

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            CompactWordDetailBlock(title: "中文释义") {
                if word.translationLines.isEmpty {
                    Text("暂无中文释义").foregroundStyle(Tokens.Colors.textTertiary)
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
                            Text(form.title).font(.caption).foregroundStyle(Tokens.Colors.textTertiary)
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
                        Text(field.title).font(.caption).foregroundStyle(Tokens.Colors.textTertiary)
                        Text(field.value).textSelection(.enabled)
                    }
                }
            }
        }
        // 用正文小字号降低常规行高，仍以系统样式缩放，辅助字号不受固定高度限制。
        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
        .foregroundStyle(Tokens.Colors.textPrimary)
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
                Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textSecondary)
            }
        }
        .onChange(of: preferences.pronunciationAccent) { _ in
            // 切换只影响下一次点击，先停止旧口音，防止旧请求晚到后仍播放之前的声音。
            model.stop()
        }
    }
}

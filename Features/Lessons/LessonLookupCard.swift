import SwiftUI

/// 这是卡片内容，不包含 overlay、拖动手柄或背景遮罩；可用高度由阅读页外壳决定。
/// 回调携带打开卡片时固定的来源，播放跳到下一句也不会让详解入口指向错误句子。
@MainActor
struct LessonLookupCard: View {
    private let input: LessonLookupCardInput
    private let onClose: () -> Void
    private let onExplain: (DictionaryLessonSource) -> Void
    @StateObject private var model: LessonLookupCardModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @Environment(\.scenePhase) private var scenePhase

    init(query: String, isSentence: Bool, translation: String? = nil,
         source: DictionaryLessonSource, service: DictionaryService,
         onClose: @escaping () -> Void, onExplain: @escaping (DictionaryLessonSource) -> Void) {
        input = LessonLookupCardInput(query: query, isSentence: isSentence, translation: translation, source: source)
        self.onClose = onClose
        self.onExplain = onExplain
        _model = StateObject(wrappedValue: LessonLookupCardModel(service: service))
        // 只在用户点美音/英音时播放；打开、关闭或切换页签都不会暂停课文。
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: service, mixesWithOthers: true))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            header
            Picker("释义内容", selection: $model.selectedTab) {
                ForEach(LessonLookupCardTab.allCases) { tab in Text(tab.title).tag(tab) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("lesson.lookup.tabs")
            // 标题与页签留在滚动区外，短卡片也能切页签；长词条不强迫外壳增高。
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    content
                    notebookControls
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Tokens.Spacing.xs)
            }
        }
        .padding(Tokens.Spacing.md)
        .background(Tokens.Colors.card)
        .tint(Tokens.Colors.primary)
        .accessibilityIdentifier("lesson.lookup.card")
        .task(id: input) {
            pronunciation.stop()
            await model.load(input)
        }
        .onDisappear { deactivate() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text(input.query.isEmpty ? "查词" : input.query)
                .font(.headline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("lesson.lookup.query")
            Button {
                deactivate()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭释义卡")
            .accessibilityIdentifier("lesson.lookup.close")
        }
    }

    @ViewBuilder private var content: some View {
        if input.kind == .sentence {
            sentenceContent
        } else if let word = model.word {
            wordContent(word)
        } else if model.isLoading {
            ProgressView("正在查词…")
        } else if let message = model.errorMessage {
            Text(message).foregroundStyle(Tokens.Colors.error)
            Button("重试查词") { Task { await model.load(input) } }
        } else {
            Text(input.query.isEmpty ? "请选择英文单词、词组或整句。" : "未找到匹配词条。")
                .foregroundStyle(Tokens.Colors.textSecondary)
            if !input.query.isEmpty {
                Button("重新查询") { Task { await model.load(input) } }
            }
        }
    }

    @ViewBuilder private var sentenceContent: some View {
        switch model.selectedTab {
        case .entry:
            readable(input.query)
        case .translation:
            readable(DictionaryText.readable(input.translation) ?? "这句话暂无翻译。")
        case .phonetic:
            Text("整句不提供词条音标。").foregroundStyle(Tokens.Colors.textSecondary)
        case .definition:
            Text("查看句子详解，了解句子结构与语法。").foregroundStyle(Tokens.Colors.textSecondary)
        }
        Button("查看句子详解") {
            // 只通知外壳打开其已有详解；卡片不自动发 AI 请求，也不控制课文音频。
            pronunciation.stop()
            onExplain(input.source)
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("lesson.lookup.explain")
    }

    @ViewBuilder private func wordContent(_ word: DictionaryWord) -> some View {
        switch model.selectedTab {
        case .entry:
            readable(word.word)
            if word.word != input.query {
                Text("查询：\(input.query)").font(.caption).foregroundStyle(Tokens.Colors.textSecondary)
            }
            ForEach(word.metadata) { field in
                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    Text(field.title).font(.caption).foregroundStyle(Tokens.Colors.textSecondary)
                    readable(field.value)
                }
            }
            if let exchange = DictionaryText.readable(word.exchange) {
                Text("词形变化").font(.headline)
                ForEach(Array(word.forms.enumerated()), id: \.offset) { _, form in
                    readable("\(form.title)：\(form.values.joined(separator: "、"))")
                }
                // 新词形编码即使当前客户端不认识，也保留原文供用户查看。
                DisclosureGroup("原始词形数据") { readable(exchange) }
            }
        case .phonetic:
            readable(DictionaryText.readable(word.phonetic) ?? "暂无音标")
            Text("词典提供单一音标；美音与英音按钮分别选择发音口音。")
                .font(.caption).foregroundStyle(Tokens.Colors.textSecondary)
            HStack {
                ForEach(DictionaryAccent.allCases) { accent in
                    Button {
                        pronunciation.play(word: word, accent: accent)
                    } label: {
                        Label(accent.title, systemImage: "speaker.wave.2.fill")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("播放\(accent.title)")
                    .accessibilityIdentifier("lesson.lookup.pronunciation.\(accent.rawValue)")
                }
                if pronunciation.isBusy {
                    Button("停止发音") { pronunciation.stop() }.frame(minHeight: 44)
                }
            }
            if pronunciation.isBusy && !pronunciation.isPlaying { ProgressView("正在准备发音…") }
            if let notice = pronunciation.notice {
                Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textSecondary)
            }
        case .definition:
            // 释义页同时保留中英文全部行，不把 summary 的首段简释当作完整内容。
            Text("中文释义").font(.headline)
            lines(word.translationLines, empty: "暂无中文释义")
            Text("英文释义").font(.headline)
            lines(word.definitionLines, empty: "暂无英文释义")
        case .translation:
            lines(word.translationLines, empty: "暂无翻译")
            if let source = word.sourceLabel {
                Text("来源：\(source)").font(.caption).foregroundStyle(Tokens.Colors.textSecondary)
            }
        }
    }

    @ViewBuilder private var notebookControls: some View {
        if model.word != nil {
            Divider()
            HStack {
                Button {
                    Task { await model.toggleFavorite() }
                } label: {
                    Label(model.isFavorite == true ? "已收藏" : (model.isFavorite == nil ? "收藏状态待确认" : "收藏"),
                          systemImage: model.isFavorite == true ? "bookmark.fill" : "bookmark")
                }
                .disabled(!model.canMutate)
                .accessibilityIdentifier("lesson.lookup.favorite")
                Spacer()
                Button {
                    Task { await model.markMastered() }
                } label: {
                    // 图标与文字同时表达状态，不能只靠颜色区分是否已掌握。
                    Label(model.isMastered ? "已掌握" : "标记掌握",
                          systemImage: model.isMastered ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .disabled(!model.canMutate || model.isMastered)
                .accessibilityIdentifier("lesson.lookup.master")
            }
            .frame(minHeight: 44)
            if model.isUpdatingNotebook { ProgressView("正在同步生词本…") }
            if let message = model.notebookError {
                Text(message).font(.footnote).foregroundStyle(Tokens.Colors.error)
            }
            if model.requiresRefresh {
                Button("重试生词本同步") { Task { await model.retryNotebook() } }
                    .disabled(model.isLoading || model.isUpdatingNotebook)
            }
        }
    }

    private func readable(_ text: String) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    @ViewBuilder private func lines(_ values: [String], empty: String) -> some View {
        if values.isEmpty { Text(empty).foregroundStyle(Tokens.Colors.textSecondary) }
        // 使用行号作标识，重复释义不会被 SwiftUI 当作同一行而丢失。
        ForEach(Array(values.enumerated()), id: \.offset) { _, value in readable(value) }
    }

    private func deactivate() {
        model.close()
        pronunciation.stop()
    }
}

import SwiftUI

/// 关闭按钮与滚动区归外层统一管理。无论播放进度如何变化，查词卡始终引用点词时的句子。
@MainActor
struct LessonLookupCard: View {
    private let input: LessonLookupCardInput
    private let sentence: LessonSentence
    private let accent: DictionaryAccent
    private let notify: (String) -> Void
    private let onWord: (String, DictionaryLessonSource) -> Void
    private let onExplain: (DictionaryLessonSource) -> Void
    @StateObject private var model: LessonLookupCardModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @StateObject private var reference: LessonSpeakingReferenceModel
    @Environment(\.scenePhase) private var scenePhase

    init(selection: LessonLookupSelection, lesson: LessonDetail, service: LessonsService,
         accent: DictionaryAccent, notify: @escaping (String) -> Void,
         onWord: @escaping (String, DictionaryLessonSource) -> Void,
         onExplain: @escaping (DictionaryLessonSource) -> Void) {
        let sentence = lesson.sentences[selection.sentenceIndex]
        self.sentence = sentence
        self.accent = accent
        self.notify = notify
        self.onWord = onWord
        self.onExplain = onExplain
        let source = DictionaryLessonSource(lessonId: lesson.id, contentVersion: lesson.version,
                                            sentenceIndex: selection.sentenceIndex)
        input = LessonLookupCardInput(query: selection.query, isSentence: selection.isSentence(in: sentence.text),
                                     translation: sentence.translation, source: source)
        _model = StateObject(wrappedValue: LessonLookupCardModel(service: service.dictionaryService))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: service.dictionaryService,
                                                                               mixesWithOthers: true))
        _reference = StateObject(wrappedValue: LessonSpeakingReferenceModel(lesson: lesson, service: service))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.input != input {
                ProgressView("正在查词…")
            } else if input.kind == .sentence {
                // 长按后拖动手柄可选整句，仍沿用原有整句翻译和句子详解入口。
                tabs
                sentenceContent
            } else if let word = model.word {
                HStack {
                    Text(verbatim: word.word).font(.title2.bold()).foregroundStyle(Tokens.Colors.primary)
                        .accessibilityIdentifier("lesson.lookup.query")
                    Spacer()
                    favorite
                }
                Button {
                    pronunciation.play(word: word, accent: accent)
                } label: {
                    HStack {
                        if let phonetic = DictionaryText.readable(word.phonetic) { Text(verbatim: phonetic) }
                        Image(systemName: "speaker.wave.2.fill")
                    }.frame(minWidth: 44, minHeight: 44)
                }.accessibilityLabel("播放\(accent.title)")
                if let notice = pronunciation.notice { Text(notice).font(.footnote) }
                Text(verbatim: word.summary).font(.headline)
                quote
                Button("查看完整释义") { onWord(word.id, input.source) }.buttonStyle(.appPrimary)
                // 原生扩展信息仍可查看，保留美音/英音、词形、掌握和生词本同步重试。
                tabs
                wordContent(word)
                notebookControls
            } else if model.isLoading {
                ProgressView("正在查词…")
            } else if let message = model.errorMessage {
                Text(message).foregroundStyle(Tokens.Colors.error)
                Button("重试查词") { Task { await model.load(input) } }
            } else {
                Text(verbatim: input.query).font(.title2.bold())
                Text("未找到匹配词条，以下为原句对照。")
                quote
                Button("朗读原句") {
                    // 独立播放器不会调用正文的 selectSentence，不会改写阅读进度。
                    let target = SpeakingTarget(contentVersion: input.source.contentVersion,
                                                sentenceIndex: input.source.sentenceIndex, text: sentence.text)
                    Task { await reference.play(target) }
                }.buttonStyle(.appSecondary).disabled(reference.isLoading)
                if let message = reference.message { Text(message).foregroundStyle(Tokens.Colors.error) }
                Button("重新查询") { reference.stop(); Task { await model.load(input) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("lesson.lookup.card")
        .task(id: input) {
            pronunciation.stop()
            reference.stop()
            await model.load(input)
        }
        .onDisappear { model.close(); pronunciation.stop(); reference.deactivate() }
        .onChange(of: scenePhase) { if $0 != .active { pronunciation.stop(); reference.stop() } }
    }

    private var quote: some View {
        LessonQuote(english: sentence.text, translation: sentence.translation, language: .bilingual)
    }

    private var favorite: some View {
        Button {
            Task {
                guard let previous = model.isFavorite else { return }
                await model.toggleFavorite()
                guard model.input == input, model.isFavorite == !previous, model.notebookError == nil else { return }
                notify(previous ? "已取消收藏" : "已收藏单词")
            }
        } label: {
            Image(systemName: model.isFavorite == true ? "bookmark.fill" : "bookmark")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(model.isFavorite == nil ? "收藏状态待确认" : (model.isFavorite == true ? "取消收藏" : "收藏单词"))
        .disabled(!model.canMutate)
        .accessibilityIdentifier("lesson.lookup.favorite")
    }

    private var tabs: some View {
        Picker("释义内容", selection: $model.selectedTab) {
            ForEach(LessonLookupCardTab.allCases) { tab in Text(tab.title).tag(tab) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("lesson.lookup.tabs")
    }

    @ViewBuilder private var sentenceContent: some View {
        switch model.selectedTab {
        case .entry:
            readable(input.query)
        case .translation:
            readable(DictionaryText.readable(input.translation) ?? "这句话暂无翻译。")
        case .phonetic:
            Text("整句不提供词条音标。").foregroundStyle(Tokens.Colors.textPrimary)
        case .definition:
            Text("查看句子详解，了解句子结构与语法。").foregroundStyle(Tokens.Colors.textPrimary)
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
                Text("查询：\(input.query)").font(.caption).foregroundStyle(Tokens.Colors.textPrimary)
            }
            ForEach(word.metadata) { field in
                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    Text(field.title).font(.caption).foregroundStyle(Tokens.Colors.textPrimary)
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
                .font(.caption).foregroundStyle(Tokens.Colors.textPrimary)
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
                Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textPrimary)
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
                Text("来源：\(source)").font(.caption).foregroundStyle(Tokens.Colors.textPrimary)
            }
        }
    }

    @ViewBuilder private var notebookControls: some View {
        if model.word != nil {
            Divider()
            HStack {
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
        if values.isEmpty { Text(empty).foregroundStyle(Tokens.Colors.textPrimary) }
        // 使用行号作标识，重复释义不会被 SwiftUI 当作同一行而丢失。
        ForEach(Array(values.enumerated()), id: \.offset) { _, value in readable(value) }
    }
}

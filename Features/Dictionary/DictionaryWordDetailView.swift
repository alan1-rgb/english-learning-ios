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
    @State private var retry = 0

    init(wordID: String, service: DictionaryService, lessonSource: DictionaryLessonSource? = nil) {
        self.wordID = wordID
        _model = StateObject(wrappedValue: DictionaryDetailModel(fetch: service.word))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: service))
        _examples = StateObject(wrappedValue: ExamplesModel(service: ExamplesService(client: service.client)))
        _collection = StateObject(wrappedValue: DictionaryCollectionModel(wordID: wordID, service: service, source: lessonSource))
    }

    var body: some View {
        List {
            if let word = model.word {
                Section {
                    Text(word.word).font(.largeTitle).fontWeight(.semibold).textSelection(.enabled)
                    if let phonetic = DictionaryText.readable(word.phonetic) {
                        Text(phonetic).foregroundStyle(Tokens.Colors.textSecondary).textSelection(.enabled)
                    }
                    if word.isYoudao {
                        Text("来源：有道词典").font(.caption).foregroundStyle(Tokens.Colors.textSecondary)
                    }
                    DictionaryPronunciationControls(word: word, model: pronunciation, preferences: session.readingPreferences)
                }
                .listRowBackground(Tokens.Colors.card)
                Section("收藏") {
                    DictionaryCollectionView(model: collection)
                }
                .listRowBackground(Tokens.Colors.card)
                DictionaryWordContent(word: word)
                Section("AI 例句") {
                    ExamplesCapabilityView(model: examples)
                    ExamplesEntryView(model: examples, target: .word(id: word.id),
                                      onWillOpen: pronunciation.stop, onWillRead: pronunciation.stop)
                }
                .listRowBackground(Tokens.Colors.card)
            } else if let message = model.errorMessage {
                Section {
                    Text(message)
                    Button("重试加载") { retry += 1 }
                }
            } else {
                ProgressView("正在读取词条…")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .tint(Tokens.Colors.primary)
        .navigationTitle("词条详情")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: DetailIdentity(id: wordID, retry: retry)) {
            pronunciation.stop()
            await model.load(id: wordID)
        }
        .task(id: wordID) { await examples.refreshCapability() }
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

    private struct DetailIdentity: Equatable {
        let id: String
        let retry: Int
    }
}

/// 释义和词形展示不依赖会话或网络，后续可直接嵌入选词弹层。
struct DictionaryWordContent: View {
    let word: DictionaryWord

    var body: some View {
        Group {
            Section("中文释义") {
                if word.translationLines.isEmpty {
                    Text("暂无中文释义").foregroundStyle(Tokens.Colors.textSecondary)
                } else {
                    lines(word.translationLines)
                }
            }
            if !word.definitionLines.isEmpty {
                Section("英文释义") { lines(word.definitionLines) }
            }
            if let exchange = DictionaryText.readable(word.exchange) {
                Section("词形变化") {
                    ForEach(Array(word.forms.enumerated()), id: \.offset) { _, form in
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                            Text(form.title).font(.caption).foregroundStyle(Tokens.Colors.textSecondary)
                            Text(form.values.joined(separator: "、")).textSelection(.enabled)
                        }
                    }
                    // 未知编码不被猜成某种词形；完整原文仍可展开查看，避免新字段被静默隐藏。
                    DisclosureGroup("原始词形数据") { Text(exchange).font(.footnote).textSelection(.enabled) }
                }
            }
            Section("词条信息") {
                ForEach(word.metadata) { field in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(field.title).font(.caption).foregroundStyle(Tokens.Colors.textSecondary)
                        Text(field.value).textSelection(.enabled)
                    }
                }
            }
        }
        .listRowBackground(Tokens.Colors.card)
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

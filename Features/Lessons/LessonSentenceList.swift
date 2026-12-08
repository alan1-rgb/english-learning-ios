import SwiftUI

/// 直接观察账号阅读偏好，避免只观察 AuthSession 时遗漏其子对象的语言变更通知。
/// 此组件只负责正文及句子操作，底部播放器仍由 LessonView 原来的 audioArea 管理。
@MainActor
struct LessonSentenceList: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    let lesson: LessonDetail
    // 查词与详解从课文服务派生，继续使用进入本页时绑定的登录会话。
    let service: LessonsService
    // 听写模型由 LessonView 持有（返回正文保留待确认提交），这里只回调句索引。
    let openDictation: (Int) -> Void
    @State private var expandedIndex: Int?
    @State private var lookupSelection: LessonLookupSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Picker("课文语言", selection: $preferences.lessonLanguage) {
                ForEach(LessonReadingLanguage.allCases) { language in
                    Text(language.title).tag(language)
                }
            }
            // 三档语言使用菜单，避免中文选项在小屏幕和辅助大字体下被分段控件截断。
            .pickerStyle(.menu)
            .accessibilityIdentifier("lesson.language")
            // 取消原来的逐句卡片间隔；分隔线使用系统 Divider，不自造描边宽度。
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lesson.sentences.enumerated()), id: \.offset) { index, sentence in
                    VStack(alignment: .leading, spacing: 0) {
                        compactRow(sentence, index: index)
                        if expandedIndex == index {
                            sentenceActions(index: index)
                        }
                        Divider()
                    }
                    .id(index)
                }
            }
        }
        .sheet(item: $lookupSelection) { selection in
            NavigationStack {
                // 复用词典搜索、词形还原和详情；这里只提供初始单词和关闭按钮。
                DictionaryLookupView(service: service.dictionaryService, initialQuery: selection.query,
                                     lessonSource: DictionaryLessonSource(lessonId: lesson.id,
                                                                         contentVersion: lesson.version,
                                                                         sentenceIndex: selection.sentenceIndex))
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("关闭") { lookupSelection = nil }
                        }
                    }
            }
        }
        // 切换语言或正文来源时收起旧操作面板，避免旧版本的跟读或例句继续占用声音。
        .onChange(of: preferences.lessonLanguage) { _ in closeActions() }
        .onChange(of: lesson.id) { _ in closeActions() }
        .onChange(of: lesson.version) { _ in closeActions() }
    }

    private func compactRow(_ sentence: LessonSentence, index: Int) -> some View {
        let presentation = LessonSentencePresentation(
            sentence: sentence, language: preferences.lessonLanguage
        )
        return HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xxs) {
            LessonSentenceText(presentation: presentation, index: index, selectSentence: {
                // 译文、标点与文字间空白继续调用原来的播放入口；单词链接独立处理查词。
                model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
            }, lookup: { word in
                // 查词详情可以发音，先停止课文及面板音频，避免两个来源同时播放。
                model.suspend()
                lookupSelection = LessonLookupSelection(sentenceIndex: index, word: word)
            })
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("lesson.sentence.\(index)")
            .accessibilityAddTraits(model.highlightedSentenceIndex == index ? .isSelected : [])
            .accessibilityHint(playbackHint(sentence))
            .accessibilityAction(named: "播放此句") {
                model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
            }
            // 操作按钮与正文按钮互为同级，避免展开、录音或生成例句时误触正文播放。
            Button {
                if expandedIndex == index { closeActions() }
                else {
                    closeActions()
                    expandedIndex = index
                }
            } label: {
                Image(systemName: expandedIndex == index ? "chevron.up" : "ellipsis")
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("第 \(index + 1) 句操作")
            .accessibilityValue(expandedIndex == index ? "已展开" : "已收起")
            .accessibilityIdentifier("lesson.actions.\(index)")
            .contextMenu {
                // 旧的朗读菜单移到操作按钮上，避免整段 contextMenu 抢走单词的长按查词。
                if model.media == nil {
                    Button {
                        model.readSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
                    } label: {
                        Label("朗读此句", systemImage: "speaker.wave.2")
                    }
                    .disabled(!model.reading.configured || model.isLoadingAudio || model.audioErrorMessage != nil)
                }
            }
        }
        // 高亮由整行浅蓝底和 VoiceOver 选中状态共同表达，不再画每句的圆角卡片。
        .background(model.highlightedSentenceIndex == index ? Tokens.Colors.surfaceBlue : .clear)
    }

    private func sentenceActions(index: Int) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            ExamplesEntryView(
                model: model.examples,
                target: .sentence(lessonId: lesson.id, contentVersion: lesson.version, sentenceIndex: index),
                onWillOpen: { model.suspend() }, onWillRead: { model.suspend() }
            )
            .accessibilityIdentifier("lesson.examples.open.\(index)")
            Button {
                model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
            } label: {
                Label("听原句", systemImage: "speaker.wave.2")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .accessibilityLabel("听第 \(index + 1) 句原句")
            .accessibilityIdentifier("lesson.listen.\(index)")
            Button { openDictation(index) } label: {
                Label("听写", systemImage: "headphones")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(index >= 200 || !(1...100).contains(lesson.version))
            .accessibilityLabel("听写第 \(index + 1) 句")
            .accessibilityIdentifier("lesson.dictation.open.\(index)")
            Button { model.openSpeaking(index) } label: {
                Label("跟读", systemImage: "mic")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(model.speaking.capabilities?.transcriptionAvailable != true)
            .accessibilityLabel("跟读第 \(index + 1) 句")
            .accessibilityIdentifier("lesson.speaking.open.\(index)")
            // 入口与结果共用一个观察子视图，流式更新不需要重建整篇课文。
            // 此组件只内嵌显示讲解，不创建 NavigationLink 或独立详解页。
            LessonExplanationView(model: model.explanation,
                                  target: LessonExplanationTarget(lesson: lesson, index: index),
                                  onWillOpen: { model.suspend() })
            if let target = model.speaking.target,
               target.sentenceIndex == index, target.contentVersion == lesson.version {
                LessonSpeakingView(model: model.speaking, target: target)
            }
        }
        .padding(.vertical, Tokens.Spacing.xs)
    }

    private func playbackHint(_ sentence: LessonSentence) -> String {
        if model.media != nil && sentence.hasTiming { return "跳转到此句播放" }
        if model.media == nil && model.reading.configured && !model.isLoadingAudio && model.audioErrorMessage == nil {
            return "朗读此句并记录阅读位置"
        }
        return "记录阅读位置"
    }

    private func closeActions() {
        // 收起面板必须停止其声音并保留跟读草稿，不能让不可见的录音继续运行。
        model.examples.close()
        model.speaking.close()
        model.explanation.close()
        lookupSelection = nil
        expandedIndex = nil
    }
}

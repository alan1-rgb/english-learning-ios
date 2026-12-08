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
    // 展开位置与 Tab 共用一个页面状态，切换时统一清理旧面板的录音、朗读和生成任务。
    @State private var actions = LessonSentenceActionState()
    @State private var lookupSelection: LessonLookupSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            // 三档语言菜单已移入课文头部，正文直接观察同一份账号偏好。
            // 取消原来的逐句卡片间隔；分隔线使用系统 Divider，不自造描边宽度。
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lesson.sentences.enumerated()), id: \.offset) { index, sentence in
                    VStack(alignment: .leading, spacing: 0) {
                        compactRow(sentence, index: index)
                        if actions.expandedIndex == index {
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
                actions.toggleSentence(index, closeContent: closeActionContent)
            } label: {
                Image(systemName: actions.expandedIndex == index ? "chevron.up" : "ellipsis")
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("第 \(index + 1) 句操作")
            .accessibilityValue(actions.expandedIndex == index ? "已展开" : "已收起")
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
            LessonSentenceActionTabs(selectedTab: actions.selectedTab, sentenceIndex: index) { tab in
                actions.select(tab, closeContent: closeActionContent)
            }
            // 只构建当前 Tab 的内容，保留现有入口、加载/错误提示和结果视图，不改为 sheet。
            // 选择 Tab 不会自动生成或录音；这些操作继续由内容区原有按钮明确触发。
            Group {
                switch actions.selectedTab {
                case .examples:
                    ExamplesEntryView(
                        model: model.examples,
                        target: .sentence(lessonId: lesson.id, contentVersion: lesson.version, sentenceIndex: index),
                        onWillOpen: { model.suspend() }, onWillRead: { model.suspend() }
                    )
                    .accessibilityIdentifier("lesson.examples.open.\(index)")
                case .dictation:
                    Button { openDictation(index) } label: {
                        Label("开始本句听写", systemImage: "headphones")
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .disabled(index >= 200 || !(1...100).contains(lesson.version))
                    .accessibilityLabel("听写第 \(index + 1) 句")
                    .accessibilityIdentifier("lesson.dictation.open.\(index)")
                case .speaking:
                    LessonSentenceSpeakingContent(model: model.speaking, contentVersion: lesson.version,
                                                  sentenceIndex: index, open: { model.openSpeaking(index) })
                case .explanation:
                    // 子视图直接观察流式模型，仍在本句下方显示讲解。
                    LessonExplanationView(model: model.explanation,
                                          target: LessonExplanationTarget(lesson: lesson, index: index),
                                          onWillOpen: { model.suspend() })
                }
            }
            .accessibilityIdentifier("lesson.actions.\(index).content.\(actions.selectedTab.rawValue)")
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
        actions.close(closeContent: closeActionContent)
    }

    private func closeActionContent() {
        // 收起或切 Tab 都停止旧内容的声音并保留跟读草稿，不能让不可见的录音继续运行。
        model.examples.close()
        model.speaking.close()
        model.explanation.close()
        lookupSelection = nil
    }
}

/// 跟读内容区直接观察子模型，让目标、录音和能力变化在这一小块视图中更新。
/// 入口和现有面板放在一起，仍由 LessonModel.openSpeaking 协调课文音频与阅读进度。
@MainActor
private struct LessonSentenceSpeakingContent: View {
    @ObservedObject var model: LessonSpeakingModel
    let contentVersion: Int
    let sentenceIndex: Int
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Button(action: open) {
                Label("开始本句跟读", systemImage: "mic")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(model.capabilities?.transcriptionAvailable != true)
            .accessibilityLabel("跟读第 \(sentenceIndex + 1) 句")
            .accessibilityIdentifier("lesson.speaking.open.\(sentenceIndex)")
            if let target = model.target,
               target.sentenceIndex == sentenceIndex, target.contentVersion == contentVersion {
                LessonSpeakingView(model: model, target: target)
            }
        }
    }
}

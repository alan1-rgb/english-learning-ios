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
    // 选区归阅读页持有，释义卡才能覆盖在 ScrollView 外侧而不挤动原文。
    @Binding var lookupSelection: LessonLookupSelection?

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
        // 半屏挂在列表外层，切句只更新模型目标，不重建或展开正文里的任何一行。
        // 系统下滑会把绑定写回 false；先 close 停录、封存草稿，再让半屏消失。
        .sheet(isPresented: Binding(
            get: { model.speaking.target != nil },
            set: { if !$0 { model.speaking.close() } }
        ), onDismiss: { model.speaking.close() }) {
            LessonSpeakingView(model: model.speaking, lesson: lesson, service: service)
        }
        // 两个大半屏与正文共用既有模型，不插入行内内容，也不因关闭改变正文的高度。
        .modifier(LessonSentenceSheets(examples: model.examples, explanation: model.explanation,
                                      onWillRead: { model.suspend() }))
        // 切换语言或正文来源时收起旧操作面板，避免旧版本的跟读或例句继续占用声音。
        .onChange(of: preferences.lessonLanguage) { _ in closeActions() }
        .onChange(of: lesson.id) { _ in closeActions() }
        .onChange(of: lesson.version) { _ in closeActions() }
    }

    private func compactRow(_ sentence: LessonSentence, index: Int) -> some View {
        let presentation = LessonSentencePresentation(
            sentence: sentence, language: preferences.lessonLanguage
        )
        return HStack(alignment: .top, spacing: Tokens.Spacing.xxs) {
            LessonSentenceText(presentation: presentation, index: index,
                               selectedWord: lookupSelection?.sentenceIndex == index ? lookupSelection?.word : nil,
                               selectSentence: {
                // 卡片打开时点击选区外的正文只关闭查词；下一次点句才改变播放位置。
                if lookupSelection != nil { lookupSelection = nil }
                else { model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext) }
            }, lookup: { word in
                // 长按和拖手柄不暂停播放器，也不修改阅读进度；查词请求由底部卡片负责。
                lookupSelection = LessonLookupSelection(sentenceIndex: index, word: word)
            })
            .frame(maxWidth: .infinity, alignment: .leading)
            .anchorPreference(key: LessonLookupAnchorKey.self, value: .bounds) { [index: $0] }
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
                // 四角星对应例句、听写、跟读与详解的统一入口；展开后仍保留同一图形。
                // 固定 44pt 触摸区只影响按钮，正文首句与后续句子共用相同排版。
                Image(systemName: "sparkle")
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                    .foregroundStyle(Tokens.Colors.primary)
                    .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                    .background(actions.expandedIndex == index ? Tokens.Colors.surfaceBlue : .clear,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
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
        // 原文与译文分行后，上下各留 4pt 即可区分相邻句子，不再叠加原来的 20pt 空白。
        // 留白在 UITextView 外侧，查词高亮与拖动手柄继续使用 TextKit 的真实字形坐标。
        .padding(.vertical, Tokens.Spacing.xxs)
        // 高亮由整行浅蓝底和 VoiceOver 选中状态共同表达，不再画每句的圆角卡片。
        .background(model.highlightedSentenceIndex == index ? Tokens.Colors.surfaceBlue : .clear)
    }

    private func sentenceActions(index: Int) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            LessonSentenceActionTabs(examples: model.examples, examplesTarget: examplesTarget(index),
                                     selectedTab: actions.selectedTab, sentenceIndex: index) { tab in
                actions.select(tab, closeContent: closeActionContent)
                // 即使再次点击已选中的 Tab，也要重新打开已下滑关闭的 sheet。
                // 例句和详解不调用 suspend，阅读位置及原来的播放状态不会因呈现而被重置。
                switch tab {
                case .examples: model.examples.open(examplesTarget(index))
                case .explanation: model.explanation.open(LessonExplanationTarget(lesson: lesson, index: index))
                case .speaking: model.openSpeaking(index)
                case .dictation: break
                }
            }
            // 例句和详解的内容完全移到 sheet；听写及跟读原来的行内入口继续保留。
            Group {
                switch actions.selectedTab {
                case .examples, .explanation:
                    EmptyView()
                case .dictation:
                    Button { openDictation(index) } label: {
                        Label("开始本句听写", systemImage: "headphones")
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .disabled(index >= 200 || !(1...100).contains(lesson.version))
                    .accessibilityLabel("听写第 \(index + 1) 句")
                    .accessibilityIdentifier("lesson.dictation.open.\(index)")
                case .speaking:
                    // 半屏关闭后仍保留固定高度的重新打开入口，关闭动作本身不改变正文排版。
                    Button { model.openSpeaking(index) } label: {
                        Label("打开本句跟读", systemImage: "mic")
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .accessibilityLabel("跟读第 \(index + 1) 句")
                    .accessibilityIdentifier("lesson.speaking.open.\(index)")
                }
            }
            .accessibilityIdentifier("lesson.actions.\(index).content.\(actions.selectedTab.rawValue)")
        }
        .padding(.vertical, Tokens.Spacing.xs)
    }

    /// 生成请求只携带当前课文版本与原始句索引，继续交给服务端查缓存或生成。
    private func examplesTarget(_ index: Int) -> ExamplesTarget {
        .sentence(lessonId: lesson.id, contentVersion: lesson.version, sentenceIndex: index)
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

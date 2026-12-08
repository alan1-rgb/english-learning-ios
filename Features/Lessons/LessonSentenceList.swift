import SwiftUI

/// 直接观察账号阅读偏好，避免只观察 AuthSession 时遗漏其子对象的语言变更通知。
/// 此组件只负责正文及句子操作，底部播放器仍由 LessonView 原来的 audioArea 管理。
@MainActor
struct LessonSentenceList: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    let lesson: LessonDetail
    // 听写模型由 LessonView 持有（返回正文保留待确认提交），这里只回调句索引。
    let openDictation: (Int) -> Void
    @State private var expandedIndex: Int?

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
            Button {
                // 点选只走原来的播放与阅读定位逻辑，不改变语言偏好或显示范围。
                model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
            } label: {
                LessonSentenceText(presentation: presentation, index: index)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lesson.sentence.\(index)")
            .accessibilityAddTraits(model.highlightedSentenceIndex == index ? .isSelected : [])
            .accessibilityHint(playbackHint(sentence))
            .contextMenu {
                if model.media == nil {
                    Button {
                        model.readSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
                    } label: {
                        Label("朗读此句", systemImage: "speaker.wave.2")
                    }
                    .disabled(!model.reading.configured || model.isLoadingAudio || model.audioErrorMessage != nil)
                }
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
        expandedIndex = nil
    }
}

/// 英文和小字译文组成同一个 Text，在同一段落内连续排版，不再上下堆两块文字。
/// 短句保持单行；长句和辅助大字号自然换行，不能用 lineLimit(1) 截断课文。
private struct LessonSentenceText: View {
    let presentation: LessonSentencePresentation
    let index: Int
    @ScaledMetric(relativeTo: .body) private var englishSize = Tokens.Typography.bodyTextMedium.size
    @ScaledMetric(relativeTo: .footnote) private var translationSize = Tokens.Typography.bodyTextSmall.size
    @ScaledMetric(relativeTo: .body) private var lineHeight = Tokens.Typography.bodyTextMedium.lineHeight

    var body: some View {
        text
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            // Speaker Table Views 101:759 未读到。本行只回退现有 Typography 的最小行高，
            // 不声称采用 Table Views 实测几何；自然字体行高更大时允许增高，不裁字。
            .frame(minHeight: lineHeight, alignment: .leading)
    }

    private var text: Text {
        if let placeholder = presentation.placeholder {
            // 缺失译文时保留句号与明确提示，方便定位；不额外显示未选择的英文。
            return Text("\(index + 1). \(placeholder)")
                .font(.system(size: translationSize))
                .foregroundColor(Tokens.Colors.textTertiary)
        }
        let english = Text(verbatim: presentation.english ?? "")
            .font(.system(size: englishSize))
            .kerning(Tokens.Typography.bodyTextMedium.letterSpacing)
            .foregroundColor(Tokens.Colors.textPrimary)
        let translation = Text(verbatim: presentation.translation ?? "")
            .font(.system(size: translationSize))
            .kerning(Tokens.Typography.bodyTextSmall.letterSpacing)
            .foregroundColor(Tokens.Colors.textTertiary)
        // 使用普通空格连接文字，不猜测设计稿中的固定列宽或两种语言的宽度比例。
        let separator = presentation.english != nil && presentation.translation != nil ? " " : ""
        return english + Text(separator) + translation
    }
}

import SwiftUI

/// 直接观察账号阅读偏好，避免只观察 AuthSession 时遗漏其子对象的语言变更通知。
/// 此组件只负责正文及句子操作，底部播放器仍由 LessonView 原来的 audioArea 管理。
@MainActor
struct LessonSentenceList: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    let lesson: LessonDetail
    @State private var revealState = LessonSentenceRevealState()
    @State private var expandedIndex: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Picker("课文语言", selection: $preferences.lessonLanguage) {
                ForEach(LessonReadingLanguage.allCases) { language in
                    Text(language.title).tag(language)
                }
            }
            // 菜单不会把四个中文选项挤进小屏幕的同一条分段控件，辅助大字体也能完整显示。
            .pickerStyle(.menu)
            .accessibilityIdentifier("lesson.language")
            if preferences.lessonLanguage == .hidden {
                Text("纯听力：先隐藏英文和译文，选中或播放到本句时揭示。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }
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
        // onAppear 在切 Tab 返回时也会调用；这里只补充揭示当前句，不能清空本次阅读记录。
        // 否则已展开的跟读面板仍有原文，正文却重新隐藏，形成同一句前后不一致的显示。
        .onAppear { revealState.reveal(model.highlightedSentenceIndex) }
        .onChange(of: model.highlightedSentenceIndex) { index in
            // 原音频定位和 TTS 已经共用这个高亮索引；直接观察它，不改播放器回调或进度保存。
            revealState.reveal(index)
        }
        .onChange(of: preferences.lessonLanguage) { _ in
            revealState.reset(activeIndex: model.highlightedSentenceIndex)
            closeActions()
        }
        .onChange(of: lesson.id) { _ in resetContent() }
        .onChange(of: lesson.version) { _ in resetContent() }
    }

    private func compactRow(_ sentence: LessonSentence, index: Int) -> some View {
        let presentation = LessonSentencePresentation(
            sentence: sentence, language: preferences.lessonLanguage,
            isRevealed: revealState.revealedIndices.contains(index)
        )
        return HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xxs) {
            Button {
                // 显式揭示也覆盖“再次点选同一句”：索引未变化时 onChange 不会触发。
                revealState.reveal(index)
                model.selectSentence(index, lookAhead: preferences.lookAhead)
            } label: {
                LessonSentenceText(presentation: presentation, index: index)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lesson.sentence.\(index)")
            .accessibilityAddTraits(model.highlightedSentenceIndex == index ? .isSelected : [])
            .accessibilityHint(presentation.isConcealed ? "揭示本句并尝试播放" : playbackHint(sentence))
            .contextMenu {
                if model.media == nil {
                    Button {
                        revealState.reveal(index)
                        model.readSentence(index, lookAhead: preferences.lookAhead)
                    } label: {
                        Label("朗读此句", systemImage: "speaker.wave.2")
                    }
                    .disabled(!model.reading.configured || model.isLoadingAudio || model.audioErrorMessage != nil)
                }
            }
            // 操作按钮与正文按钮互为同级，避免展开、录音或生成例句时误触正文播放。
            // 纯听力中尚未揭示的行不提供这些可能泄露原句的面板，也不引入查词抽屉。
            if !presentation.isConcealed {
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

    private func resetContent() {
        revealState.reset(activeIndex: model.highlightedSentenceIndex)
        closeActions()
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
            // 隐藏行只构造句号和提示文字，辅助功能树中同样没有英文或中文答案。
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

import SwiftUI

/// 正文只负责排版与事件分发；面板状态及打开面板时的停音由外层阅读页管理。
@MainActor
struct LessonSentenceList: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    let lesson: LessonDetail
    let lookupSelection: LessonLookupSelection?
    let onLookup: (LessonLookupSelection) -> Void
    let closeLookup: () -> Void

    var body: some View {
        // 相邻句块不额外留空；每句自己的上下 8pt 留白保持稳定、紧凑的触摸区域。
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lesson.sentences.enumerated()), id: \.offset) { index, sentence in
                sentenceRow(sentence, index: index)
                    .id(index)
            }
        }
    }

    private func sentenceRow(_ sentence: LessonSentence, index: Int) -> some View {
        let current = model.currentSentenceIndex == index
        let presentation = LessonSentencePresentation(sentence: sentence, language: preferences.lessonLanguage)
        return LessonSentenceText(
            presentation: presentation, index: index, current: current,
            largeText: preferences.largeText,
            selectedWord: lookupSelection?.sentenceIndex == index ? lookupSelection?.word : nil,
            lookupIsPresented: lookupSelection != nil,
            selectSentence: { selectSentence(index) },
            lookup: { onLookup(LessonLookupSelection(sentenceIndex: index, word: $0)) },
            closeLookup: closeLookup
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        // 锚点只包住实际文字，查词卡定位不会被句行留白改变。
        .anchorPreference(key: LessonLookupAnchorKey.self, value: .bounds) { [index: $0] }
        .accessibilityIdentifier("lesson.sentence.\(index)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint(playbackHint(sentence))
        .accessibilityAction(named: "播放此句") { selectSentence(index) }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // 透明点击层只覆盖行内空白；不把手势挂在文字父视图上，避免与点词查义争抢。
            Color.clear.contentShape(Rectangle()).onTapGesture { selectSentence(index) }
        }
        .background {
            // 上报当前句包含上下留白的完整行高，外层据此把超高句定位到句首。
            GeometryReader { geometry in
                Color.clear.preference(key: LessonCurrentHeightKey.self, value: current ? geometry.size.height : 0)
            }
        }
    }

    private func selectSentence(_ index: Int) {
        // 查词开启时本次正文点击只关闭；下一次点击才进入原有选句业务。
        if lookupSelection != nil { closeLookup() }
        else { model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext) }
    }

    private func playbackHint(_ sentence: LessonSentence) -> String {
        if model.media != nil && sentence.hasTiming { return "跳转到此句播放" }
        if model.media == nil && model.reading.configured && !model.isLoadingAudio && model.audioErrorMessage == nil {
            return "朗读此句并记录阅读位置"
        }
        return "记录阅读位置"
    }
}

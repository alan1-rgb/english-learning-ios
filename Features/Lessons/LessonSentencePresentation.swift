import Foundation

/// 先决定允许显示哪些文字，再交给 SwiftUI 排版。
/// 隐藏模式不能仅用透明度遮住 Text，否则 VoiceOver 仍可能读出尚未揭示的答案。
struct LessonSentencePresentation: Equatable {
    let english: String?
    let translation: String?
    let isConcealed: Bool

    init(sentence: LessonSentence, language: LessonReadingLanguage, isRevealed: Bool) {
        isConcealed = language == .hidden && !isRevealed
        english = !isConcealed && language != .translation ? sentence.text : nil
        translation = !isConcealed && language != .english && !sentence.translation.isEmpty
            ? sentence.translation : nil
    }

    /// 仅译文模式遇到缺失译文时明确说明，不偷偷回退英文，避免改变用户选择的学习方式。
    var placeholder: String? {
        if isConcealed { return "点按揭示本句" }
        if english == nil && translation == nil { return "暂无译文" }
        return nil
    }
}

/// 揭示记录只属于当前课文的本次阅读，不写入账号偏好。
/// Set 可以保留已听过的句子；播放进入下一句时不会重新遮住前一句。
struct LessonSentenceRevealState {
    private(set) var revealedIndices: Set<Int> = []

    mutating func reveal(_ index: Int?) {
        guard let index = index, index >= 0 else { return }
        revealedIndices.insert(index)
    }

    /// 切换语言、课文或正文版本时重新开始；当前选中句仍按 revealActive 的语义揭示。
    mutating func reset(activeIndex: Int?) {
        revealedIndices.removeAll()
        reveal(activeIndex)
    }
}

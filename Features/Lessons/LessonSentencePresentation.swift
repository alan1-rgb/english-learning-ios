import Foundation

/// 先按语言偏好选出文字，再交给 SwiftUI 排版；未选中的语言不进入 Text 或辅助功能文本。
/// 显示范围只由三档语言决定，选中、播放或切换 Tab 都不会改变它。
struct LessonSentencePresentation: Equatable {
    let english: String?
    let translation: String?

    init(sentence: LessonSentence, language: LessonReadingLanguage) {
        english = language != .translation ? sentence.text : nil
        translation = language != .english && !sentence.translation.isEmpty ? sentence.translation : nil
    }

    /// 仅译文模式遇到缺失译文时明确说明，不偷偷回退英文，避免改变用户选择的学习方式。
    var placeholder: String? {
        if english == nil && translation == nil { return "暂无译文" }
        return nil
    }
}

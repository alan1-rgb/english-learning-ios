import XCTest
@testable import EnglishLearning

/// 用实际渲染前的展示数据验证语言边界，尤其防止纯听力模式通过辅助功能泄露答案。
final class LessonSentencePresentationTests: XCTestCase {
    private let sentence = LessonSentence(text: "Excuse me!", translation: "对不起！", startMs: 0, endMs: 1000)

    func testBilingualEnglishAndTranslationModes() {
        let bilingual = LessonSentencePresentation(sentence: sentence, language: .bilingual, isRevealed: false)
        XCTAssertEqual(bilingual.english, "Excuse me!")
        XCTAssertEqual(bilingual.translation, "对不起！")
        XCTAssertFalse(bilingual.isConcealed)
        XCTAssertNil(bilingual.placeholder)
        let english = LessonSentencePresentation(sentence: sentence, language: .english, isRevealed: true)
        XCTAssertEqual(english.english, "Excuse me!")
        XCTAssertNil(english.translation, "已经揭示过的句子也必须遵守仅英文档位")
        let translation = LessonSentencePresentation(sentence: sentence, language: .translation, isRevealed: true)
        XCTAssertNil(translation.english)
        XCTAssertEqual(translation.translation, "对不起！")
    }

    func testListeningModeRemovesBothLanguagesUntilRevealed() {
        let hidden = LessonSentencePresentation(sentence: sentence, language: .hidden, isRevealed: false)
        XCTAssertTrue(hidden.isConcealed)
        XCTAssertNil(hidden.english)
        XCTAssertNil(hidden.translation)
        XCTAssertEqual(hidden.placeholder, "点按揭示本句")
        let revealed = LessonSentencePresentation(sentence: sentence, language: .hidden, isRevealed: true)
        XCTAssertFalse(revealed.isConcealed)
        XCTAssertEqual(revealed.english, "Excuse me!")
        XCTAssertEqual(revealed.translation, "对不起！")
        XCTAssertNil(revealed.placeholder)
    }

    func testMissingTranslationNeverFallsBackToEnglishInTranslationMode() {
        let untranslated = LessonSentence(text: "Excuse me!", translation: "", startMs: nil, endMs: nil)
        let translation = LessonSentencePresentation(sentence: untranslated, language: .translation, isRevealed: false)
        XCTAssertNil(translation.english)
        XCTAssertNil(translation.translation)
        XCTAssertEqual(translation.placeholder, "暂无译文")
        let bilingual = LessonSentencePresentation(sentence: untranslated, language: .bilingual, isRevealed: false)
        XCTAssertEqual(bilingual.english, "Excuse me!")
        XCTAssertNil(bilingual.translation)
        XCTAssertNil(bilingual.placeholder)
    }

    func testPlaybackAndRepeatedSelectionKeepPreviouslyRevealedSentences() {
        var state = LessonSentenceRevealState()
        XCTAssertTrue(state.revealedIndices.isEmpty)
        state.reveal(0)
        state.reveal(1)
        state.reveal(1)
        // 音频进入句间空隙或播放结束后切 Tab 返回都可能给出 nil；
        // onAppear 与播放回调一样只追加揭示，不能重新遮住听过的句子或已展开的跟读原文。
        state.reveal(nil)
        state.reveal(-1)
        XCTAssertEqual(state.revealedIndices, Set([0, 1]))
        let next = LessonSentencePresentation(sentence: sentence, language: .hidden,
                                             isRevealed: state.revealedIndices.contains(2))
        XCTAssertTrue(next.isConcealed)
    }

    func testLanguageAndContentResetClearOldRevealsButKeepActiveSentence() {
        var state = LessonSentenceRevealState()
        state.reveal(0)
        state.reveal(1)
        state.reset(activeIndex: 2)
        XCTAssertEqual(state.revealedIndices, Set([2]))
        // 新课文没有有效当前句时，上一课文相同索引的揭示状态不能残留。
        state.reset(activeIndex: nil)
        XCTAssertTrue(state.revealedIndices.isEmpty)
    }
}

import XCTest
@testable import EnglishLearning

/// 验证三档语言的实际展示数据；未选择的语言不能通过 Text 或 VoiceOver 意外显示。
final class LessonSentencePresentationTests: XCTestCase {
    private let sentence = LessonSentence(text: "Excuse me!", translation: "对不起！", startMs: 0, endMs: 1000)

    func testBilingualEnglishAndTranslationModes() {
        // 明确列出全部菜单选项，防止把盲听模式重新加入语言选择。
        XCTAssertEqual(LessonReadingLanguage.allCases, [.bilingual, .english, .translation])
        let bilingual = LessonSentencePresentation(sentence: sentence, language: .bilingual)
        XCTAssertEqual(bilingual.english, "Excuse me!")
        XCTAssertEqual(bilingual.translation, "对不起！")
        XCTAssertNil(bilingual.placeholder)
        let english = LessonSentencePresentation(sentence: sentence, language: .english)
        XCTAssertEqual(english.english, "Excuse me!")
        XCTAssertNil(english.translation)
        XCTAssertNil(english.placeholder)
        let translation = LessonSentencePresentation(sentence: sentence, language: .translation)
        XCTAssertNil(translation.english)
        XCTAssertEqual(translation.translation, "对不起！")
        XCTAssertNil(translation.placeholder)
    }

    func testMissingTranslationNeverFallsBackToEnglishInTranslationMode() {
        let untranslated = LessonSentence(text: "Excuse me!", translation: "", startMs: nil, endMs: nil)
        let translation = LessonSentencePresentation(sentence: untranslated, language: .translation)
        XCTAssertNil(translation.english)
        XCTAssertNil(translation.translation)
        XCTAssertEqual(translation.placeholder, "暂无译文")
        let bilingual = LessonSentencePresentation(sentence: untranslated, language: .bilingual)
        XCTAssertEqual(bilingual.english, "Excuse me!")
        XCTAssertNil(bilingual.translation)
        XCTAssertNil(bilingual.placeholder)
    }
}

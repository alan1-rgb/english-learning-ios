import UIKit
import XCTest
@testable import EnglishLearning

/// 验证生产正文使用的链接范围和动作分流，不依赖外部词典服务或真实播放音频。
@MainActor
final class LessonLookupTests: XCTestCase {
    func testWordsKeepContractionsAndHyphensWithoutPunctuation() {
        let words = LessonLookupWord.words(in: "😀 ‘Don’t’ re-read, don't! 123 中文")
        XCTAssertEqual(words.map(\.text), ["Don’t", "re-read", "don't"])
        // emoji 占两个 UTF-16 单元；此断言防止点击范围偏移到错误单词。
        XCTAssertEqual(words.first?.range, NSRange(location: 4, length: 5))
        XCTAssertEqual(LessonLookupSelection(sentenceIndex: 0, word: words[0]).query, "Don't")
        XCTAssertEqual(LessonLookupWord.words(in: "café cafe\u{301}").map(\.text), ["café", "cafe\u{301}"])
    }

    func testTapAndLongPressOpenSameWordWithoutPlayingSentence() throws {
        var selected: [LessonLookupWord] = []
        var plays = 0
        let text = makeText(language: .bilingual, select: { plays += 1 }, lookup: { selected.append($0) })
        let coordinator = text.makeCoordinator()
        let word = try XCTUnwrap(LessonLookupWord.words(in: "Hello, world!").last)
        let view = UITextView()
        for interaction in [UITextItemInteraction.invokeDefaultAction, .presentActions] {
            XCTAssertFalse(coordinator.textView(view, shouldInteractWith: word.url, in: word.range, interaction: interaction))
        }
        XCTAssertEqual(selected.map(\.text), ["world", "world"])
        XCTAssertEqual(plays, 0)
        coordinator.selectSentence()
        XCTAssertEqual(plays, 1, "句子操作仍使用原来的播放回调")
    }

    func testThreeLanguagesPreserveTextAndOnlyEnglishHasLookupLinks() {
        for language in LessonReadingLanguage.allCases {
            let text = makeText(language: language)
            let content = text.attributedText
            var queries: [String] = []
            content.enumerateAttribute(.link, in: NSRange(location: 0, length: content.length)) { value, range, _ in
                if value != nil { queries.append((content.string as NSString).substring(with: range)) }
            }
            switch language {
            case .bilingual:
                XCTAssertEqual(content.string, "Hello, world! 你好，世界！")
                XCTAssertEqual(queries, ["Hello", "world"])
            case .english:
                XCTAssertEqual(content.string, "Hello, world!")
                XCTAssertEqual(queries, ["Hello", "world"])
            case .translation:
                XCTAssertEqual(content.string, "你好，世界！")
                XCTAssertTrue(queries.isEmpty)
            }
        }
    }

    func testMissingTranslationDoesNotExposeEnglishLookup() {
        let sentence = LessonSentence(text: "Secret answer.", translation: "", startMs: nil, endMs: nil)
        let text = LessonInteractiveText(
            presentation: LessonSentencePresentation(sentence: sentence, language: .translation),
            index: 2, englishSize: 16, translationSize: 14, selectSentence: {}, lookup: { _ in }
        )
        XCTAssertEqual(text.attributedText.string, "3. 暂无译文")
        text.attributedText.enumerateAttribute(.link, in: NSRange(location: 0, length: text.attributedText.length)) { value, _, _ in
            XCTAssertNil(value, "只显示译文时，缺失译文也不能泄露英文查词入口")
        }
    }

    func testRepeatedWordsHaveDistinctSheetIdentities() {
        let words = LessonLookupWord.words(in: "go go")
        XCTAssertNotEqual(LessonLookupSelection(sentenceIndex: 0, word: words[0]).id,
                          LessonLookupSelection(sentenceIndex: 0, word: words[1]).id)
        XCTAssertNotEqual(LessonLookupSelection(sentenceIndex: 0, word: words[0]).id,
                          LessonLookupSelection(sentenceIndex: 1, word: words[0]).id)
    }

    private func makeText(language: LessonReadingLanguage, select: @escaping () -> Void = {},
                          lookup: @escaping (LessonLookupWord) -> Void = { _ in }) -> LessonInteractiveText {
        let sentence = LessonSentence(text: "Hello, world!", translation: "你好，世界！", startMs: nil, endMs: nil)
        return LessonInteractiveText(presentation: LessonSentencePresentation(sentence: sentence, language: language),
                                     index: 0, englishSize: 16, translationSize: 14,
                                     selectSentence: select, lookup: lookup)
    }
}

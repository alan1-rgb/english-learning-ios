import UIKit
import XCTest
@testable import EnglishLearning

/// 使用真实 UITextView 排版与生产选区模型，验证 Unicode、换行和点按/长按的行为边界。
@MainActor
final class LessonLookupTests: XCTestCase {
    func testWordsKeepContractionsAndHyphensWithoutPunctuation() {
        let words = LessonLookupWord.words(in: "😀 ‘Don’t’ re-read, don't! 123 中文")
        XCTAssertEqual(words.map(\.text), ["Don’t", "re-read", "don't"])
        XCTAssertEqual(words.first?.range, NSRange(location: 4, length: 5))
        XCTAssertEqual(LessonLookupSelection(sentenceIndex: 0, word: words[0]).query, "Don't")
        XCTAssertEqual(LessonLookupWord.words(in: "café cafe\u{301}").map(\.text), ["café", "cafe\u{301}"])
    }

    func testTapPlaysAndLongPressSelectsWithoutPlaying() throws {
        var selected: [LessonLookupWord] = []
        var plays = 0
        let text = makeText(language: .bilingual, select: { plays += 1 }, lookup: { selected.append($0) })
        let coordinator = text.makeCoordinator()
        let view = LessonSelectionTextView()
        coordinator.install(on: view)
        let hold = try XCTUnwrap(view.gestureRecognizers?.first { $0.name == "lesson.lookup.longPress" }
                                as? UILongPressGestureRecognizer)
        XCTAssertEqual(hold.minimumPressDuration, 0.2)
        XCTAssertEqual(hold.allowableMovement, 10)
        coordinator.selectSentence()
        XCTAssertEqual(plays, 1)
        XCTAssertTrue(selected.isEmpty, "点词与点句共享播放入口，不触发查词")
        XCTAssertTrue(coordinator.beginSelection(at: 8, in: view))
        XCTAssertEqual(selected.map(\.text), ["world"])
        XCTAssertEqual(plays, 1, "长按只选择英文，不调用播放入口")
        XCTAssertFalse(coordinator.beginSelection(at: 5, in: view), "标点不能触发查词")
        XCTAssertFalse(coordinator.beginSelection(at: 15, in: view), "中文译文不能触发查词")
    }

    func testThreeLanguagesPreserveTextWithoutLinks() {
        for language in LessonReadingLanguage.allCases {
            let content = makeText(language: language).attributedText
            switch language {
            case .bilingual: XCTAssertEqual(content.string, "Hello, world! 你好，世界！")
            case .english: XCTAssertEqual(content.string, "Hello, world!")
            case .translation: XCTAssertEqual(content.string, "你好，世界！")
            }
            content.enumerateAttribute(.link, in: NSRange(location: 0, length: content.length)) { value, _, _ in
                XCTAssertNil(value, "不再使用单词链接，防止系统短按打开词典")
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
        XCTAssertFalse(text.makeCoordinator().beginSelection(at: 0, in: LessonSelectionTextView()))
    }

    func testHandlesExpandPhraseAndWholeSentenceThenShrink() throws {
        var selection = try XCTUnwrap(LessonTextSelection(english: "‘We re-read café today!’", character: 5))
        XCTAssertEqual(selection.word.text, "re-read")
        selection.move(.end, to: 13)
        XCTAssertEqual(selection.word.text, "re-read café")
        selection.move(.start, to: 0)
        XCTAssertEqual(selection.word.text, "We re-read café")
        selection.move(.end, to: 500)
        XCTAssertEqual(selection.word.text, "‘We re-read café today!’", "整句选区包含引号和末尾标点")
        XCTAssertTrue(LessonLookupSelection(sentenceIndex: 0, word: selection.word).isSentence(in: selection.english))
        selection.move(.start, to: 5)
        XCTAssertEqual(selection.word.text, "re-read café today")
        XCTAssertFalse(selection.includesWholeSentence)
    }

    func testSingleWordSentenceStaysDictionaryUntilHandleExpansion() throws {
        var selection = try XCTUnwrap(LessonTextSelection(english: "Hello", character: 1))
        XCTAssertFalse(LessonLookupSelection(sentenceIndex: 0, word: selection.word).isSentence(in: "Hello"))
        let restored = try XCTUnwrap(LessonTextSelection(english: "Hello", word: selection.word))
        XCTAssertFalse(restored.includesWholeSentence)
        selection.move(.end, to: 99)
        XCTAssertTrue(LessonLookupSelection(sentenceIndex: 0, word: selection.word).isSentence(in: "Hello"))
        XCTAssertTrue(try XCTUnwrap(LessonTextSelection(english: "Hello", word: selection.word)).includesWholeSentence)
    }

    func testHandlesCannotCrossOrIncludeTranslation() throws {
        var selection = try XCTUnwrap(LessonTextSelection(english: "one two three", character: 5))
        selection.move(.start, to: 100)
        XCTAssertEqual(selection.word.text, "two")
        selection.move(.end, to: -10)
        XCTAssertEqual(selection.word.text, "two")
        selection.move(.end, to: 999)
        XCTAssertEqual(selection.word.text, "two three")
        selection.move(.start, to: -999)
        XCTAssertEqual(selection.word.text, "one two three")
    }

    func testUTF16SelectionAcrossEmojiNewlineAndCombiningAccent() throws {
        let english = "😀 Don’t\nre-read cafe\u{301}!"
        var selection = try XCTUnwrap(LessonTextSelection(english: english, character: 4))
        XCTAssertEqual(selection.word.range, NSRange(location: 3, length: 5))
        selection.move(.end, to: (english as NSString).length - 2)
        XCTAssertEqual(selection.word.text, english)
        XCTAssertEqual(selection.word.range.length, (english as NSString).length)
        XCTAssertNil(LessonTextSelection(english: english, character: 0))
        XCTAssertNil(LessonTextSelection(english: "中文 123", character: 0))
    }

    func testRepeatedWordsAndChangedRangesHaveDistinctIdentities() throws {
        let words = LessonLookupWord.words(in: "go go")
        XCTAssertNotEqual(LessonLookupSelection(sentenceIndex: 0, word: words[0]).id,
                          LessonLookupSelection(sentenceIndex: 0, word: words[1]).id)
        XCTAssertNotEqual(LessonLookupSelection(sentenceIndex: 0, word: words[0]).id,
                          LessonLookupSelection(sentenceIndex: 1, word: words[0]).id)
        var selection = try XCTUnwrap(LessonTextSelection(english: "go go", character: 0))
        selection.move(.end, to: 4)
        XCTAssertNotEqual(LessonLookupSelection(sentenceIndex: 0, word: words[0]).id,
                          LessonLookupSelection(sentenceIndex: 0, word: selection.word).id)
    }

    func testWrappedTextHitTestingHandlesAndClearingDoNotChangeLayout() throws {
        let text = makeText(language: .bilingual)
        let view = LessonSelectionTextView()
        view.frame = CGRect(x: 0, y: 0, width: 100, height: 120)
        view.attributedText = text.attributedText
        view.layoutIfNeeded()
        let initialSize = view.sizeThatFits(CGSize(width: 100, height: 1000))
        // 以首次排版后的副本作基准，保留系统为中文补充的字体属性，检查选区操作本身没有改文字。
        let laidOutContent = NSAttributedString(attributedString: view.attributedText)
        view.selection = try XCTUnwrap(LessonTextSelection(english: "Hello, world!", character: 8))
        view.layoutIfNeeded()
        XCTAssertFalse(view.startHandle.isHidden)
        XCTAssertFalse(view.endHandle.isHidden)
        let glyph = view.layoutManager.glyphIndexForCharacter(at: 8)
        let rect = view.layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer)
        let character = try XCTUnwrap(view.character(at: CGPoint(x: rect.midX, y: rect.midY), exact: true))
        XCTAssertTrue(NSLocationInRange(character, NSRange(location: 7, length: 5)))
        XCTAssertNil(view.character(at: CGPoint(x: 99, y: 110), exact: true))
        view.selection = nil
        view.layoutIfNeeded()
        XCTAssertTrue(view.startHandle.isHidden)
        XCTAssertTrue(view.endHandle.isHidden)
        XCTAssertEqual(view.attributedText, laidOutContent)
        XCTAssertEqual(view.text, text.attributedText.string)
        XCTAssertEqual(view.sizeThatFits(CGSize(width: 100, height: 1000)), initialSize,
                       "关闭只移除临时高亮和手柄，正文高度和排版不能变化")
    }

    private func makeText(language: LessonReadingLanguage, select: @escaping () -> Void = {},
                          lookup: @escaping (LessonLookupWord) -> Void = { _ in }) -> LessonInteractiveText {
        let sentence = LessonSentence(text: "Hello, world!", translation: "你好，世界！", startMs: nil, endMs: nil)
        return LessonInteractiveText(presentation: LessonSentencePresentation(sentence: sentence, language: language),
                                     index: 0, englishSize: 16, translationSize: 14,
                                     selectSentence: select, lookup: lookup)
    }
}

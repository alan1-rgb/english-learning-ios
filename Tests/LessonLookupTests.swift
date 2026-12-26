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

    func testWordAndSentenceTapsAreExclusiveAndLongPressStillSelects() throws {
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
        // 用真实排版后的字形中心驱动生产短按入口，验证标点和译文不会被当成相邻单词。
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        view.attributedText = text.attributedText
        view.layoutIfNeeded()
        func tap(_ offset: Int) {
            let glyph = view.layoutManager.glyphIndexForCharacter(at: offset)
            let rect = view.layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                                       in: view.textContainer)
            coordinator.handleTap(at: CGPoint(x: rect.midX, y: rect.midY), in: view)
        }
        tap(1)
        XCTAssertEqual(selected.map(\.text), ["Hello"])
        XCTAssertEqual(plays, 0)
        tap(5)
        tap(15)
        coordinator.handleTap(at: CGPoint(x: 280, y: 10), in: view)
        XCTAssertEqual(plays, 3)
        var closed = false
        coordinator.parent.lookupIsPresented = true
        coordinator.parent.closeLookup = { closed = true }
        tap(8)
        XCTAssertTrue(closed)
        XCTAssertEqual(selected.count, 1)
        coordinator.parent.lookupIsPresented = false
        XCTAssertTrue(coordinator.beginSelection(at: 8, in: view))
        XCTAssertEqual(selected.map(\.text), ["Hello", "world"])
        XCTAssertEqual(plays, 3, "长按只选择英文，不调用播放入口")
        XCTAssertFalse(coordinator.beginSelection(at: 5, in: view), "标点不能触发查词")
        XCTAssertFalse(coordinator.beginSelection(at: 15, in: view), "中文译文不能触发查词")
    }

    func testThreeLanguagesPreserveTextWithoutLinks() {
        for language in LessonReadingLanguage.allCases {
            let content = makeText(language: language).attributedText
            switch language {
            case .bilingual: XCTAssertEqual(content.string, "Hello, world!\n你好，世界！")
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

    func testReadingLineHeightAndBilingualParagraphBreak() throws {
        // 检查 TextKit 实际使用的两套段落属性，双语间距只能出现一次。
        for language in LessonReadingLanguage.allCases {
            let content = makeText(language: language).attributedText
            if language != .translation {
                let style = try XCTUnwrap(content.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertEqual(style.minimumLineHeight, 22.72, accuracy: 0.01)
                XCTAssertEqual(style.paragraphSpacing, language == .bilingual ? 3 : 0)
                XCTAssertEqual(style.maximumLineHeight, 0)
            }
            if language != .english {
                let style = try XCTUnwrap(content.attribute(.paragraphStyle, at: content.length - 1,
                                                            effectiveRange: nil) as? NSParagraphStyle)
                XCTAssertEqual(style.minimumLineHeight, 19.32, accuracy: 0.01)
                XCTAssertEqual(style.maximumLineHeight, 0)
            }
            XCTAssertEqual(content.string.contains("\n"), language == .bilingual)
        }
    }

    func testCurrentSentenceUsesBlueBoldForBothLanguages() throws {
        let content = makeText(language: .bilingual, current: true).attributedText
        let englishFont = try XCTUnwrap(content.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let translationStart = ("Hello, world!" as NSString).length + 1
        let translationFont = try XCTUnwrap(content.attribute(.font, at: translationStart, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(englishFont.pointSize, 16, accuracy: 0.01)
        XCTAssertEqual(translationFont.pointSize, 14, accuracy: 0.01)
        XCTAssertTrue(englishFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertTrue(translationFont.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertEqual(content.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor,
                       UIColor(Tokens.Colors.primary))
        XCTAssertEqual(content.attribute(.foregroundColor, at: translationStart, effectiveRange: nil) as? UIColor,
                       UIColor(Tokens.Colors.primary))
    }

    func testBilingualTextMeasuresTwoCompactLinesAndSingleLanguageOneLine() {
        // 使用真正的 UITextView 测高：双语必须占两行，单语仍只占一行；不靠固定外框伪造换行。
        // 系统按像素取整可能产生不到 1pt 的误差，字号放大不属于此默认字号测试。
        for language in LessonReadingLanguage.allCases {
            let view = LessonSelectionTextView()
            view.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
            view.attributedText = makeText(language: language).attributedText
            view.layoutIfNeeded()
            let size = view.sizeThatFits(CGSize(width: 320, height: 1000))
            XCTAssertEqual(size.height, language == .bilingual ? 45.04 : (language == .english ? 22.72 : 19.32), accuracy: 1,
                           "双语段间留 3pt，单语不保留译文的占位")
            XCTAssertEqual(view.textContainerInset, .zero, "行外留白不能变成文本内部偏移，否则手柄和命中位置需要额外换算")
            XCTAssertFalse(view.isScrollEnabled)
        }
    }

    func testScaledLineHeightAndLargerFontAreNotClipped() throws {
        // 模拟外层 ScaledMetric 传入放大后的字号和行高，保证 TextKit 也收到相同目标值。
        // 检查字号放大时，行高也按比例增加，不限制最大高度。
        for englishSize in [CGFloat(32), CGFloat(64)] {
            let text = makeText(language: .english, englishSize: englishSize)
            let paragraph = try XCTUnwrap(text.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                                         as? NSParagraphStyle)
            XCTAssertEqual(paragraph.minimumLineHeight, englishSize * 1.42)
            XCTAssertEqual(paragraph.maximumLineHeight, 0)
            let view = LessonSelectionTextView()
            view.frame = CGRect(x: 0, y: 0, width: 1000, height: 300)
            view.attributedText = text.attributedText
            view.layoutIfNeeded()
            let height = view.sizeThatFits(CGSize(width: 1000, height: 1000)).height
            // 新版紧凑正文按 1.42 倍字体行高测量；小于旧固定 48pt 不代表被裁切。
            XCTAssertGreaterThanOrEqual(height, englishSize * 1.42)
            XCTAssertGreaterThanOrEqual(height, UIFont.systemFont(ofSize: englishSize).lineHeight.rounded(.down))
        }
    }

    func testFirstSentenceUsesSameStyleAndTranslationCannotBeSelected() throws {
        // 章节编号属于普通句子内容，不能因位于索引 0 就使用标题字号或更大行高。
        let sentence = LessonSentence(text: "Lesson 2", translation: "第2课", startMs: nil, endMs: nil)
        let presentation = LessonSentencePresentation(sentence: sentence, language: .bilingual)
        let first = LessonInteractiveText(presentation: presentation, index: 0, englishSize: 16,
                                          translationSize: 14, selectSentence: {}, lookup: { _ in })
        let later = LessonInteractiveText(presentation: presentation, index: 4, englishSize: 16,
                                          translationSize: 14, selectSentence: {}, lookup: { _ in })
        XCTAssertEqual(first.attributedText, later.attributedText)
        XCTAssertEqual(first.attributedText.string, "Lesson 2\n第2课")
        let view = LessonSelectionTextView()
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 200)
        view.attributedText = first.attributedText
        view.layoutIfNeeded()
        let translationStart = (sentence.text as NSString).length + 1
        let glyph = view.layoutManager.glyphIndexForCharacter(at: translationStart)
        let rect = view.layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                                   in: view.textContainer)
        let character = try XCTUnwrap(view.character(at: CGPoint(x: rect.midX, y: rect.midY), exact: true))
        XCTAssertEqual(character, translationStart)
        XCTAssertFalse(first.makeCoordinator().beginSelection(at: character, in: view),
                       "译文独立成行后仍不能成为英文查词选区")
        XCTAssertTrue(first.makeCoordinator().beginSelection(at: 0, in: view))
        XCTAssertEqual(view.selection?.word.text, "Lesson")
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

    func testWrappedLineHeightKeepsLookupAndHandleCoordinatesAligned() throws {
        // 60pt 宽度不足以放下两个英文词，强制自然换行；不靠手工换行制造测试结果。
        let text = makeText(language: .bilingual)
        let view = LessonSelectionTextView()
        view.frame = CGRect(x: 0, y: 0, width: 60, height: 300)
        view.attributedText = text.attributedText
        view.layoutIfNeeded()
        let manager = view.layoutManager
        let firstGlyph = manager.glyphIndexForCharacter(at: 0)
        let secondGlyph = manager.glyphIndexForCharacter(at: 7)
        let firstLine = manager.lineFragmentRect(forGlyphAt: firstGlyph, effectiveRange: nil)
        let secondLine = manager.lineFragmentRect(forGlyphAt: secondGlyph, effectiveRange: nil)
        XCTAssertEqual(firstLine.height, 22.72, accuracy: 1)
        XCTAssertEqual(secondLine.minY - firstLine.minY, 22.72, accuracy: 1,
                       "最小行高应真正拉开相邻英文行，而不只是增高外层视图")

        // 用第二行的真实字形中心进行命中，再调用生产长按的选词入口；应选中 world 而不是上一行。
        let glyphRect = manager.boundingRect(forGlyphRange: NSRange(location: secondGlyph, length: 1), in: view.textContainer)
        let character = try XCTUnwrap(view.character(at: CGPoint(x: glyphRect.midX, y: glyphRect.midY), exact: true))
        XCTAssertTrue(text.makeCoordinator().beginSelection(at: character, in: view))
        view.layoutIfNeeded()
        XCTAssertEqual(view.selection?.word.text, "world")
        XCTAssertEqual(view.startHandle.frame.minY, glyphRect.minY - 12, accuracy: 0.5)

        // 高亮框来自 TextKit 当前字形矩形；修改行高后，绘制层不能继续使用旧的垂直位置。
        let selectedRange = try XCTUnwrap(view.selection?.word.range)
        let selectedGlyphs = manager.glyphRange(forCharacterRange: selectedRange, actualCharacterRange: nil)
        var expectedRects: [CGRect] = []
        manager.enumerateEnclosingRects(forGlyphRange: selectedGlyphs, withinSelectedGlyphRange: selectedGlyphs,
                                        in: view.textContainer) { rect, _ in expectedRects.append(rect) }
        XCTAssertFalse(expectedRects.isEmpty)
        // 22.72pt 是小数行高；CALayer 的 frame 由 position 和 bounds 换算，浮点加减不能用 == 比较。
        // 容差仅 0.001pt，远小于一个屏幕像素：实际错行或可见的偏移仍会失败，并输出矩形便于定位。
        let actualRects = (view.layer.sublayers ?? []).filter { $0.backgroundColor != nil }.map(\.frame)
        for rect in expectedRects {
            XCTAssertTrue(actualRects.contains {
                abs($0.minX - rect.minX) < 0.001 && abs($0.minY - rect.minY) < 0.001 &&
                abs($0.width - rect.width) < 0.001 && abs($0.height - rect.height) < 0.001
            }, "高亮应贴合字形：expected=\(rect)，actual=\(actualRects)")
        }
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

    func testLeadingEightPointEdgeIgnoresLongPressForSystemBackGesture() {
        // 方案 B 第 3.3 阶段 1 & 4.1 节：屏幕左侧 < 8.0pt 绝对让权给系统侧滑返回，>= 8.0pt 正常允许长按查词。
        XCTAssertEqual(LessonInteractiveText.Coordinator.longPressLeadingEdgeExclusion, 8.0, accuracy: 0.001)
        XCTAssertTrue(LessonInteractiveText.Coordinator.shouldIgnoreLongPress(windowX: -1.0))
        XCTAssertTrue(LessonInteractiveText.Coordinator.shouldIgnoreLongPress(windowX: 0.0))
        XCTAssertTrue(LessonInteractiveText.Coordinator.shouldIgnoreLongPress(windowX: 7.99))
        XCTAssertTrue(LessonInteractiveText.Coordinator.shouldIgnoreLongPress(windowX: .nan))
        XCTAssertFalse(LessonInteractiveText.Coordinator.shouldIgnoreLongPress(windowX: 8.0))
        XCTAssertFalse(LessonInteractiveText.Coordinator.shouldIgnoreLongPress(windowX: 16.0))
        XCTAssertFalse(LessonInteractiveText.Coordinator.shouldIgnoreLongPress(windowX: 120.0))
    }

    func testCompactBilingualTextKeepsMeasuredLineHeightsAndCurrentEmphasis() {
        let sentence = LessonSentence(text: "This is a deliberately longer sentence that wraps naturally on a phone screen.",
                                      translation: "这是一句专门用于检查手机屏幕自然换行的较长译文。", startMs: nil, endMs: nil)
        let text = LessonInteractiveText(
            presentation: LessonSentencePresentation(sentence: sentence, language: .bilingual),
            index: 0, current: true, englishSize: 16, translationSize: 14,
            selectSentence: {}, lookup: { _ in }
        )
        let englishStyle = text.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let translationStart = (sentence.text as NSString).length + 1
        let translationStyle = text.attributedText.attribute(.paragraphStyle, at: translationStart, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(englishStyle?.minimumLineHeight ?? 0, 22.72, accuracy: 0.01)
        XCTAssertEqual(englishStyle?.paragraphSpacing ?? 0, 3, accuracy: 0.01)
        XCTAssertEqual(translationStyle?.minimumLineHeight ?? 0, 19.32, accuracy: 0.01)
        XCTAssertEqual(text.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont,
                       UIFont.systemFont(ofSize: 16, weight: .bold))
        XCTAssertEqual(text.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor,
                       UIColor(Tokens.Colors.primary))

        // 390pt 设备扣除正文两侧 16pt 留白后，UITextView 必须完整测量换行后的自然高度。
        let view = LessonSelectionTextView()
        view.attributedText = text.attributedText
        let measured = view.sizeThatFits(CGSize(width: 358, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertGreaterThan(measured.height, 22.72 + 19.32 + 3)
        XCTAssertLessThanOrEqual(measured.width, 358)
    }

    // 默认使用生产字号；允许传入放大的字号和行高，复用同一夹具检查辅助大字体。
    private func makeText(language: LessonReadingLanguage, englishSize: CGFloat = 16, current: Bool = false,
                          select: @escaping () -> Void = {},
                          lookup: @escaping (LessonLookupWord) -> Void = { _ in }) -> LessonInteractiveText {
        let sentence = LessonSentence(text: "Hello, world!", translation: "你好，世界！", startMs: nil, endMs: nil)
        return LessonInteractiveText(presentation: LessonSentencePresentation(sentence: sentence, language: language),
                                     index: 0, current: current, englishSize: englishSize, translationSize: englishSize * (14.0 / 16),
                                     selectSentence: select, lookup: lookup)
    }
}

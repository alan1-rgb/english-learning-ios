import XCTest
@testable import EnglishLearning

/// 验证逐句听写展示辅助逻辑：覆盖切句边界、锁定禁切、提交前防泄题与进度文案。
final class DictationPresentationTests: XCTestCase {
    func testPreviousAndNextBoundaries() {
        // 第 1 句不能再点上一句，但可以点下一句；不会循环跳到末句。
        XCTAssertFalse(DictationPresentation.canSelectPrevious(index: 0, canSelect: true))
        XCTAssertTrue(DictationPresentation.canSelectNext(index: 0, sentenceCount: 3, canSelect: true))

        // 中间句两侧均可切换。
        XCTAssertTrue(DictationPresentation.canSelectPrevious(index: 1, canSelect: true))
        XCTAssertTrue(DictationPresentation.canSelectNext(index: 1, sentenceCount: 3, canSelect: true))

        // 末句可以点上一句，但不能再点下一句。
        XCTAssertTrue(DictationPresentation.canSelectPrevious(index: 2, canSelect: true))
        XCTAssertFalse(DictationPresentation.canSelectNext(index: 2, sentenceCount: 3, canSelect: true))

        // 只有 1 句或空课时，左右都必须禁用。
        XCTAssertFalse(DictationPresentation.canSelectPrevious(index: 0, canSelect: true))
        XCTAssertFalse(DictationPresentation.canSelectNext(index: 0, sentenceCount: 1, canSelect: true))
        XCTAssertFalse(DictationPresentation.canSelectNext(index: 0, sentenceCount: 0, canSelect: true))
    }

    func testSelectionLockedWhileSubmittingOrPending() {
        // 提交中或存在待确认提交时，canSelect 为 false，即使在中间句也必须禁止切句。
        XCTAssertFalse(DictationPresentation.canSelectPrevious(index: 1, canSelect: false))
        XCTAssertFalse(DictationPresentation.canSelectNext(index: 1, sentenceCount: 5, canSelect: false))
    }

    func testRevealedTranslationGuardsAgainstSpoilerBeforeSubmit() throws {
        let sentence = LessonSentence(text: "Hello, world!", translation: "  你好，世界！  ", startMs: 0, endMs: 500)
        let emptyTranslationSentence = LessonSentence(text: "Hi.", translation: "   \n ", startMs: 0, endMs: 200)
        let attempt = try JSONDecoder().decode(DictationAttempt.self, from: dictationAttemptData())

        // 提交前（result == nil）绝不能返回译文，防止提前泄题。
        XCTAssertNil(DictationPresentation.revealedTranslation(sentence: sentence, result: nil))
        // 拿到判分结果后才返回去除首尾空白的译文。
        XCTAssertEqual(DictationPresentation.revealedTranslation(sentence: sentence, result: attempt), "你好，世界！")
        // 译文为空白或句子不存在时返回 nil，避免页面出现空白行。
        XCTAssertNil(DictationPresentation.revealedTranslation(sentence: emptyTranslationSentence, result: attempt))
        XCTAssertNil(DictationPresentation.revealedTranslation(sentence: nil, result: attempt))
    }

    func testProgressTextFormattingAndClamping() {
        XCTAssertEqual(DictationPresentation.progressText(completed: 0, total: 6), "本轮已提交 0 / 6 句")
        XCTAssertEqual(DictationPresentation.progressText(completed: 2, total: 6), "本轮已提交 2 / 6 句")
        XCTAssertEqual(DictationPresentation.progressText(completed: 6, total: 6), "本轮已完成 · 6 / 6 句")
        // 极端输入也应被安全钳制，不产生负数或超出总数。
        XCTAssertEqual(DictationPresentation.progressText(completed: -1, total: 3), "本轮已提交 0 / 3 句")
        XCTAssertEqual(DictationPresentation.progressText(completed: 10, total: 3), "本轮已完成 · 3 / 3 句")
        XCTAssertEqual(DictationPresentation.progressText(completed: 0, total: 0), "本轮已提交 0 / 0 句")
    }
}

import XCTest
@testable import EnglishLearning

/// 比较的是转写文本的词序，不是发音。直接列出预期差异，避免在测试里复制动态规划算法。
final class TranscriptComparisonTests: XCTestCase {
    func testCaseAndPunctuationAreIgnored() {
        let comparison = TranscriptComparison(expected: "Hello, WORLD! Good-day.", actual: "hello world good day")
        XCTAssertFalse(comparison.isTooLong)
        XCTAssertEqual(comparison.changes, [equal("hello"), equal("world"), equal("good"), equal("day")])
        XCTAssertTrue(comparison.differences.isEmpty)
    }

    func testInternalApostrophesArePreservedAndCurlyApostrophesNormalize() {
        // 词内撇号属于单词；包在整个单词外面的引号只是标点。
        let comparison = TranscriptComparison(expected: "‘DON’T’ stop O’Neill's 'car'.", actual: "don't stop o'neill's car")
        XCTAssertEqual(comparison.changes, [equal("don't"), equal("stop"), equal("o'neill's"), equal("car")])
        XCTAssertTrue(comparison.differences.isEmpty)
        XCTAssertEqual(TranscriptComparison(expected: "don't", actual: "dont").differences,
                       [change(.replacement, "don't", "dont")])
    }

    func testReplacementKeepsExpectedAndActualWords() {
        let comparison = TranscriptComparison(expected: "I like cats", actual: "I love cats")
        XCTAssertEqual(comparison.changes, [equal("i"), change(.replacement, "like", "love"), equal("cats")])
        XCTAssertEqual(comparison.differences, [change(.replacement, "like", "love")])
    }

    func testMissingWordHasNoActualWord() {
        XCTAssertEqual(TranscriptComparison(expected: "we really like tea", actual: "we like tea").changes,
                       [equal("we"), change(.missing, "really", nil), equal("like"), equal("tea")])
    }

    func testExtraWordHasNoExpectedWord() {
        XCTAssertEqual(TranscriptComparison(expected: "we like tea", actual: "we really like tea").changes,
                       [equal("we"), change(.extra, nil, "really"), equal("like"), equal("tea")])
    }

    func testEmptyAndPunctuationOnlyInputs() {
        for text in ["", " \n\t", "...!? — ‘ ’ '"] {
            let comparison = TranscriptComparison(expected: text, actual: "")
            XCTAssertFalse(comparison.isTooLong)
            XCTAssertTrue(comparison.changes.isEmpty)
            XCTAssertTrue(comparison.differences.isEmpty)
        }
        XCTAssertEqual(TranscriptComparison(expected: "one two", actual: "").changes,
                       [change(.missing, "one", nil), change(.missing, "two", nil)])
        XCTAssertEqual(TranscriptComparison(expected: "", actual: "one two").changes,
                       [change(.extra, nil, "one"), change(.extra, nil, "two")])
    }

    func testRepeatedWordsHaveStableAlignment() {
        // 从末尾回溯会先匹配最后的 go，因此缺失/多出的都是最前面的那个 go。
        XCTAssertEqual(TranscriptComparison(expected: "go go now", actual: "go now").changes,
                       [change(.missing, "go", nil), equal("go"), equal("now")])
        XCTAssertEqual(TranscriptComparison(expected: "go now", actual: "go go now").changes,
                       [change(.extra, nil, "go"), equal("go"), equal("now")])
        // 两次替换与一次删除加一次插入成本相同；公开规则优先选择替换。
        XCTAssertEqual(TranscriptComparison(expected: "a b", actual: "b a").changes,
                       [change(.replacement, "a", "b"), change(.replacement, "b", "a")])
    }

    func testUnicodeLettersNumbersAndUTF16Offsets() {
        // emoji 占多个 UTF-16 单元，放在词前可发现把 UTF-16 下标误当 Swift 字符下标的问题。
        // 连续汉字按当前分词规则算一个词；数字也保留，不会被当作标点扔掉。
        let comparison = TranscriptComparison(expected: "😀 CAFÉ，世界！ ΑΘΉΝΑ １２３ 𐐀", actual: "café 世界 αθήνα １２３ 𐐨")
        XCTAssertFalse(comparison.isTooLong)
        XCTAssertEqual(comparison.changes,
                       [equal("café"), equal("世界"), equal("αθήνα"), equal("１２３"), equal("𐐨")])
        XCTAssertTrue(comparison.differences.isEmpty)
    }

    func testCanonicallyEquivalentUnicodeSpellingHasNoDifference() {
        // 两种写法显示为同一个 café：第一种 é 是单个标量，第二种是 e 加组合重音。
        // 交换参考文本与实际文本，保证两边都经过相同的 Unicode 归一化处理。
        for pair in [("café", "cafe\u{301}"), ("cafe\u{301}", "café")] {
            let comparison = TranscriptComparison(expected: pair.0, actual: pair.1)
            XCTAssertFalse(comparison.isTooLong)
            XCTAssertEqual(comparison.changes, [equal("café")])
            XCTAssertTrue(comparison.differences.isEmpty)
        }
    }

    func testCombiningMarksRemainPartOfWordsWhenNoPrecomposedCharacterExists() {
        // q 加组合重音没有对应的单个预组合字符，所以仅做 NFC 还不够，分词也必须保留标记。
        // 如果分词把重音丢掉，q́ 与 q 会被错误判成相同。
        let accented = "q\u{301}"
        XCTAssertEqual(TranscriptComparison(expected: accented, actual: "q").differences,
                       [change(.replacement, accented, "q")])
        XCTAssertEqual(TranscriptComparison(expected: "नमस्ते", actual: "नमस्ते").changes,
                       [equal("नमस्ते")])
    }

    func testExactly512WordsAreComparedOnEitherSide() {
        let text = Array(repeating: "word", count: 512).joined(separator: " ")
        let both = TranscriptComparison(expected: text, actual: text)
        XCTAssertFalse(both.isTooLong)
        XCTAssertEqual(both.changes.count, 512)
        XCTAssertTrue(both.changes.allSatisfy { $0 == equal("word") })
        XCTAssertTrue(both.differences.isEmpty)
        let missing = TranscriptComparison(expected: text, actual: "")
        XCTAssertFalse(missing.isTooLong)
        XCTAssertEqual(missing.differences, Array(repeating: change(.missing, "word", nil), count: 512))
        let extra = TranscriptComparison(expected: "", actual: text)
        XCTAssertFalse(extra.isTooLong)
        XCTAssertEqual(extra.differences, Array(repeating: change(.extra, nil, "word"), count: 512))
    }

    func test513WordsOnEitherSideStopComparisonInsteadOfTruncating() {
        let text = Array(repeating: "word", count: 513).joined(separator: " ")
        for pair in [(text, "word"), ("word", text), (text, text)] {
            let comparison = TranscriptComparison(expected: pair.0, actual: pair.1)
            XCTAssertTrue(comparison.isTooLong)
            XCTAssertTrue(comparison.changes.isEmpty)
            XCTAssertTrue(comparison.differences.isEmpty)
        }
    }

    func testLimitCountsWordsRatherThanCharactersOrPunctuation() {
        let singleWord = String(repeating: "a", count: 600)
        let comparison = TranscriptComparison(expected: singleWord, actual: singleWord)
        XCTAssertFalse(comparison.isTooLong)
        XCTAssertEqual(comparison.changes, [equal(singleWord)])
        let punctuation = String(repeating: "! ", count: 600)
        XCTAssertFalse(TranscriptComparison(expected: punctuation, actual: "").isTooLong)
    }

    private func equal(_ word: String) -> TranscriptComparison.Change {
        change(.equal, word, word)
    }

    private func change(_ kind: TranscriptComparison.Kind, _ expected: String?, _ actual: String?) -> TranscriptComparison.Change {
        TranscriptComparison.Change(kind: kind, expected: expected, actual: actual)
    }
}

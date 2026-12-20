import XCTest
@testable import EnglishLearning

/// 校验词书管理与词书内单词的纯展示逻辑以及 WordbookWord -> DictionaryWord 字段映射。
final class WordbookPresentationTests: XCTestCase {
    func testRowSubtitleShowsWordCountAndPriority() {
        let book = Wordbook(
            id: "101",
            bookKey: "cet4",
            name: "四级核心词",
            type: "public",
            source: "system",
            sourceVersion: "v1",
            tags: "cet4",
            wordCount: 3200,
            enabled: true,
            newWordPriority: 20
        )

        XCTAssertEqual(WordbookPresentation.rowSubtitle(for: book), "3200 词 · 优先级 20")
    }

    func testFormattedPhoneticWrapsPlainPhoneticAndHandlesEmptyValues() {
        XCTAssertEqual(WordbookPresentation.formattedPhonetic("ˈhɑːbə"), "/ˈhɑːbə/")
        XCTAssertEqual(WordbookPresentation.formattedPhonetic("/ˈhɑːbə/"), "/ˈhɑːbə/")
        XCTAssertEqual(WordbookPresentation.formattedPhonetic("[ˈhɑːbə]"), "[ˈhɑːbə]")
        XCTAssertNil(WordbookPresentation.formattedPhonetic(nil))
        XCTAssertNil(WordbookPresentation.formattedPhonetic("   "))
    }

    func testWordbookWordConvertsToDictionaryWordWithAllFieldsPreserved() {
        // 验证词书词条转成词典词条时保留完整字段，朗读播放器与详情展示不会丢失任意元数据。
        let sourceWord = WordbookWord(
            id: "9007199254740993",
            word: "harbor",
            phonetic: "ˈhɑːbər",
            definition: "n. a place on the coast where vessels may find shelter",
            translation: "n. 海港，避风港",
            pos: "n",
            exchange: "s:harbors/p:harbored",
            tags: "cet4 ky",
            source: "youdao",
            collins: 3,
            oxford: 1,
            bnc: 2500,
            frq: 1800
        )

        let dictionaryWord = sourceWord.dictionaryWord

        XCTAssertEqual(dictionaryWord.id, sourceWord.id)
        XCTAssertEqual(dictionaryWord.word, sourceWord.word)
        XCTAssertEqual(dictionaryWord.phonetic, sourceWord.phonetic)
        XCTAssertEqual(dictionaryWord.definition, sourceWord.definition)
        XCTAssertEqual(dictionaryWord.translation, sourceWord.translation)
        XCTAssertEqual(dictionaryWord.pos, sourceWord.pos)
        XCTAssertEqual(dictionaryWord.exchange, sourceWord.exchange)
        XCTAssertEqual(dictionaryWord.tags, sourceWord.tags)
        XCTAssertEqual(dictionaryWord.source, sourceWord.source)
        XCTAssertEqual(dictionaryWord.collins, sourceWord.collins)
        XCTAssertEqual(dictionaryWord.oxford, sourceWord.oxford)
        XCTAssertEqual(dictionaryWord.bnc, sourceWord.bnc)
        XCTAssertEqual(dictionaryWord.frq, sourceWord.frq)
    }
}

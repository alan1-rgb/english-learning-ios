import Foundation
import XCTest
@testable import EnglishLearning

final class DictionaryPresentationTests: XCTestCase {
    func testDetailRenderingUsesSeparateTranslationAndDefinitionLinesWithoutMutatingDTO() throws {
        let word = try JSONDecoder().decode(DictionaryWord.self, from: Data(dictionaryFullFixture.utf8))
        XCTAssertEqual(word.translationLines, ["v. 跑", "n. 奔跑"])
        XCTAssertEqual(word.definitionLines, ["v. move quickly", "n. an act of running"])
        XCTAssertEqual(word.translation, "v. 跑\\nn. 奔跑", "W1 的转换只能发生在展示层")
        XCTAssertEqual(word.metadata, [
            DictionaryField(title: "词性", value: "v.; n."), DictionaryField(title: "标签", value: "cet4 cet6"),
            DictionaryField(title: "柯林斯星级", value: "5"), DictionaryField(title: "牛津词汇标记", value: "1"),
            DictionaryField(title: "BNC 词频", value: "120"), DictionaryField(title: "词频", value: "90"),
            DictionaryField(title: "来源", value: "ECDICT"), DictionaryField(title: "词条 ID", value: "9223372036854775806")
        ])
    }

    func testLiteralAndRealNewlinesCRLFBlankLinesAndUnicode() {
        XCTAssertEqual(DictionaryText.lines(" n. 第一行\\r\\n\\n n. 第二行\r\n\n第三行\r第四行 "),
                       ["n. 第一行", "n. 第二行", "第三行", "第四行"])
        XCTAssertEqual(DictionaryText.lines(" café\\nnaïve "), ["café", "naïve"])
        XCTAssertEqual(DictionaryText.lines(nil), [])
        XCTAssertEqual(DictionaryText.lines(" \n\\n "), [])
        XCTAssertEqual(DictionaryText.lines("同一行\n同一行"), ["同一行", "同一行"], "重复释义不能被错误去重")
    }

    func testFormsCoverEveryKnownCodeAndPreserveMultipleValues() {
        let forms = DictionaryWordForm.parse("p:learnt, learned/d:learnt,learned/i:learning/3:learns/r:better/t:best/s:words/0:learn/1:1/x:unknown/broken/p:/d: , ")
        XCTAssertEqual(forms.map(\.title), ["过去式", "过去分词", "现在分词", "第三人称单数", "比较级", "最高级", "复数", "原形"])
        XCTAssertEqual(forms[0].values, ["learnt", "learned"])
        XCTAssertEqual(forms[1].values, ["learnt", "learned"])
        XCTAssertEqual(forms.last?.values, ["learn"])
        XCTAssertTrue(DictionaryWordForm.parse(nil).isEmpty)
        XCTAssertTrue(DictionaryWordForm.parse("1:2/x:foo").isEmpty, "词性编号和未知编码不应猜成词形")
    }

    func testOptionalFieldsSupportNullAndMissingAndYoudaoAttributionIsExplicit() throws {
        let missing = try dictionaryTestWord()
        let null = try JSONDecoder().decode(DictionaryWord.self, from: Data(#"{"id":"7","word":"word","phonetic":null,"definition":null,"translation":null,"pos":null,"collins":null,"oxford":null,"bnc":null,"frq":null,"exchange":null,"tags":null,"source":null}"#.utf8))
        for word in [missing, null] {
            XCTAssertTrue(word.translationLines.isEmpty)
            XCTAssertTrue(word.definitionLines.isEmpty)
            XCTAssertTrue(word.forms.isEmpty)
            XCTAssertNil(word.sourceLabel)
            XCTAssertEqual(word.summary, "暂无释义")
            XCTAssertEqual(word.metadata, [DictionaryField(title: "词条 ID", value: word.id)])
        }
        let youdao = try JSONDecoder().decode(DictionaryWord.self, from: Data(#"{"id":"8","word":"word","translation":"词；单词","source":"youdao"}"#.utf8))
        XCTAssertTrue(youdao.isYoudao)
        XCTAssertEqual(youdao.sourceLabel, "有道词典")
        XCTAssertEqual(youdao.summary, "词")
        XCTAssertFalse(missing.isYoudao)
    }

    func testSummaryFallsBackToDefinitionAndZeroMetadataIsNotDropped() throws {
        let word = try JSONDecoder().decode(DictionaryWord.self, from: Data(#"{"id":"7","word":"word","translation":" ","definition":"first; second","oxford":0,"collins":0,"source":"custom"}"#.utf8))
        XCTAssertEqual(word.summary, "first")
        XCTAssertEqual(word.metadata.first?.value, "0")
        XCTAssertEqual(word.metadata[1], DictionaryField(title: "牛津词汇标记", value: "0"))
        XCTAssertEqual(word.sourceLabel, "custom")
    }
}

@MainActor
final class DictionaryDetailTests: XCTestCase {
    func testLoadsFullDetailFromNetworkAndPreparesRenderingData() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [Data(dictionaryFullFixture.utf8)]) }
        let service = dictionaryTestService(harness)
        let model = DictionaryDetailModel(fetch: service.word)
        await model.load(id: "9223372036854775806")
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.word?.translationLines, ["v. 跑", "n. 奔跑"])
        XCTAssertEqual(model.word?.forms.first?.values, ["ran"])
    }

    func testMissingWordHasSpecificMessageAndRetryCanLoad() async throws {
        var missing = true
        let word = try dictionaryTestWord()
        let model = DictionaryDetailModel(fetch: { _ in
            if missing { throw APIError.http(statusCode: 404, code: "WORD_NOT_FOUND", message: "词条不存在") }
            return word
        })
        await model.load(id: "7")
        XCTAssertNil(model.word)
        XCTAssertEqual(model.errorMessage, "该词条已不存在，请返回重新搜索。")
        XCTAssertFalse(model.isLoading)
        missing = false
        await model.load(id: "7")
        XCTAssertEqual(model.word, word)
        XCTAssertNil(model.errorMessage)
    }

    func testLateDetailAndFailureCannotOverwriteNewWord() async throws {
        for fail in [false, true] {
            let gate = DictionaryTestGate()
            let old = try dictionaryTestWord(id: "1", word: "old")
            let latest = try dictionaryTestWord(id: "2", word: "new")
            let model = DictionaryDetailModel(fetch: { id in
                if id == "1" {
                    try await gate.wait()
                    if fail { throw URLError(.timedOut) }
                    return old
                }
                return latest
            })
            let task = Task { await model.load(id: "1") }
            try await gate.waitForCount(1)
            await model.load(id: "2")
            gate.releaseAll()
            await task.value
            XCTAssertEqual(model.word, latest)
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
        }
    }

    func testCancellationAndPageRemovalDoNotPublishLateDetail() async throws {
        for leavePage in [false, true] {
            let gate = DictionaryTestGate()
            let word = try dictionaryTestWord()
            let model = DictionaryDetailModel(fetch: { _ in try await gate.wait(); return word })
            let task = Task { await model.load(id: "7") }
            try await gate.waitForCount(1)
            if leavePage { model.cancel() } else { task.cancel() }
            gate.releaseAll()
            await task.value
            XCTAssertNil(model.word)
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
        }
    }
}

import Foundation
// 布局测试直接测量真实 SwiftUI 内容，确保紧凑布局仍适应小屏和辅助字号。
import SwiftUI
import UIKit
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

/// 详情图标必须使用真实账号状态和既有写入协议，不能把本地切换图标当作保存成功。
@MainActor
final class DictionaryNotebookStateTests: XCTestCase {
    func testStatusLookupPreservesOpaqueCursorAndLargeIDWithoutUsingNeighborState() async throws {
        let id = "9223372036854775806"
        let cursor = "0009223372036854775806:+/=&下一页"
        let script = WordbookResponseScript([
            try notebookPage(["9223372036854775807"], next: cursor), try notebookPage([]),
            try notebookPage([]), try notebookPage([]),
            try notebookRows([notebookWordFixture(id, status: .mastered, favorite: false)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = DictionaryNotebookStateModel(wordID: id, service: dictionaryTestService(harness))
        await model.load()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.favorite, "相邻收藏词不能误当作目标词的状态")
        XCTAssertTrue(model.mastered)
        XCTAssertEqual(try wordbookQuery(harness.requests[0])["afterId"], "0")
        XCTAssertEqual(try wordbookQuery(harness.requests[1])["afterId"], cursor)
        XCTAssertEqual(try wordbookQuery(harness.requests[4])["filter"], "mastered")
        XCTAssertTrue(harness.requests.allSatisfy { $0.httpMethod == "GET" })
        await model.markMastered()
        XCTAssertEqual(harness.requests.count, 5, "已掌握状态不能重复写入")
    }

    func testFavoritePatchOnlyChangesFavoriteAndUnknownStateBlocksWrites() async throws {
        let script = WordbookResponseScript([
            MockHTTPResponse(statusCode: 503),
            // 返回错词分类中的未收藏行即可确认状态，不需要伪造新词版本。
            try notebookPage([]), try notebookRows([notebookWordFixture(favorite: false)]),
            MockHTTPResponse(statusCode: 204), MockHTTPResponse(statusCode: 204)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = DictionaryNotebookStateModel(wordID: "101", service: dictionaryTestService(harness))
        await model.load()
        XCTAssertFalse(model.hasLoaded)
        await model.toggleFavorite()
        await model.markMastered()
        XCTAssertEqual(harness.requests.count, 1)
        await model.load()
        await model.toggleFavorite()
        XCTAssertTrue(model.favorite)
        await model.toggleFavorite()
        XCTAssertFalse(model.favorite)
        let patches = harness.requests.filter { $0.httpMethod == "PATCH" }
        XCTAssertEqual(patches.count, 2)
        for (index, request) in patches.enumerated() {
            XCTAssertEqual(request.url?.path, "/api/v1/me/words/101")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["favorite"], "不清错词、不恢复状态、不提交正式复习")
            XCTAssertEqual(body["favorite"] as? Bool, index == 0)
        }
    }

    func testLessonFavoritePreservesOriginalSource() async throws {
        let script = WordbookResponseScript([
            try notebookPage([]), try notebookRows([notebookWordFixture(favorite: false)]),
            MockHTTPResponse(statusCode: 204)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = DictionaryNotebookStateModel(wordID: "101", service: dictionaryTestService(harness),
                                                 source: DictionaryLessonSource(lessonId: "42", contentVersion: 3, sentenceIndex: 7))
        await model.load()
        await model.toggleFavorite()
        XCTAssertTrue(model.favorite)
        let request = try XCTUnwrap(harness.requests.last)
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertEqual(request.url?.path, "/api/v1/lessons/42/words/101")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Int])
        XCTAssertEqual(body, ["contentVersion": 3, "sentenceIndex": 7])
    }

    func testMasterConflictRequiresReloadAndUsesFreshNotebookVersion() async throws {
        let script = WordbookResponseScript([
            try notebookPage(["101"]), MockHTTPResponse(statusCode: 409),
            try notebookPage(["101"], version: 20), try notebookStatus(.mastered, version: 21)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = DictionaryNotebookStateModel(wordID: "101", service: dictionaryTestService(harness))
        await model.load()
        await model.markMastered()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.mastered)
        XCTAssertNotNil(model.errorMessage)
        await model.markMastered()
        await model.toggleFavorite()
        XCTAssertEqual(harness.requests.count, 2, "版本冲突后必须人工刷新，不能自动重放写入")
        await model.load()
        await model.markMastered()
        XCTAssertTrue(model.mastered)
        XCTAssertTrue(model.favorite, "标记掌握不顺带取消收藏")
        XCTAssertNil(model.errorMessage)
        let writes = harness.requests.filter { $0.httpMethod == "PUT" }
        XCTAssertEqual(writes.count, 2)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(writes[1])) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["status", "expectedVersion"])
        XCTAssertEqual(body["status"] as? String, "mastered")
        XCTAssertEqual(body["expectedVersion"] as? Int, 20)
        XCTAssertTrue(harness.requests.allSatisfy { $0.url?.path != "/api/v1/reviews" })
    }

    func testUnclassifiedWordUsesReadOnlyPreviewRatherThanGuessingZeroVersion() async throws {
        // 活跃且没有标记的旧词可能不在四种分类中，预览返回的版本也可能不为零。
        let script = WordbookResponseScript([
            try notebookPage([]), try notebookPage([]), try notebookPage([]), try notebookPage([]),
            try wordbookJSON(["wordId": "101", "version": 12, "ratings": [:] as [String: String]]),
            try notebookStatus(.mastered, version: 13)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = DictionaryNotebookStateModel(wordID: "101", service: dictionaryTestService(harness))
        await model.load()
        await model.markMastered()
        XCTAssertTrue(model.mastered)
        XCTAssertEqual(harness.requests[4].url?.path, "/api/v1/study/cards/101/preview")
        XCTAssertEqual(harness.requests[4].httpMethod, "GET")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(harness.requests[5])) as? [String: Any])
        XCTAssertEqual(body["expectedVersion"] as? Int, 12)
    }

    func testCyclicStateCursorDoesNotPretendWordIsUncollected() async throws {
        // 与课文点词卡一致：未完整读取不能下“未收藏”的结论，也不允许操作未知状态。
        let script = WordbookResponseScript([try notebookPage([], next: "same"), try notebookPage([], next: "same")])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = DictionaryNotebookStateModel(wordID: "101", service: dictionaryTestService(harness))
        await model.load()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        await model.toggleFavorite()
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testUnconfirmedSaveKeepsOldIconAndBlocksDuplicateClicks() async throws {
        let gate = NotebookResponseGate(expectation(description: "暂扣词典收藏"))
        defer { gate.release() }
        let script = WordbookResponseScript([
            try notebookPage([]), try notebookRows([notebookWordFixture(favorite: false)]),
            MockHTTPResponse(statusCode: 503)
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if request.httpMethod == "PATCH" { gate.wait() }
            return response
        }
        let model = DictionaryNotebookStateModel(wordID: "101", service: dictionaryTestService(harness))
        await model.load()
        let saving = Task { await model.toggleFavorite() }
        await fulfillment(of: [gate.started], timeout: 2)
        XCTAssertFalse(model.favorite, "服务器回执到达前不能提前填充收藏图标")
        await model.toggleFavorite()
        await model.markMastered()
        XCTAssertEqual(harness.requests.count, 3)
        gate.release()
        await saving.value
        XCTAssertFalse(model.favorite)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
    }
}

/// 两处详情复用同一组件，直接测量真实组件高度，防止恢复为每行带大留白的分组列表。
@MainActor
final class DictionaryCompactLayoutTests: XCTestCase {
    func testExpansionReplacesControlAnimationAndImmediatelyAcceptsReversal() {
        // 记录真正写回原绑定的值和事务，而不是按弹簧时长猜测什么时候能再点。
        var expanded = false
        var writes: [Bool] = []
        var updates: [Transaction] = []
        let state = Binding<Bool>(get: { expanded }, set: { value, transaction in
            expanded = value
            writes.append(value)
            updates.append(transaction)
        })
        let control = state.wordDetailExpansion(reduceMotion: false).animation(Tokens.Motion.standard)
        XCTAssertFalse(control.wrappedValue)
        for target in [true, false, true] {
            control.wrappedValue = target
            XCTAssertEqual(state.wrappedValue, target)
        }
        // 系统重复提交当前值时，不应多一段空动画或多一次写回。
        control.wrappedValue = true
        XCTAssertEqual(writes, [true, false, true])
        for update in updates {
            XCTAssertEqual(update.animation, Tokens.Motion.cardExpand)
            XCTAssertTrue(update.disablesAnimations, "不能让子视图的隐式动画再覆盖显式弹簧")
        }

        // 若原状态直接变化，控件应立即读到它，不经过另一份缓存或再写回一次。
        expanded = false
        XCTAssertFalse(control.wrappedValue)
        XCTAssertEqual(writes.count, 3)
    }

    func testExpansionHonorsReduceMotionAndDisabledParentTransaction() {
        // 两条禁动路径都要覆盖控件传来的非空动画，同时保留开关写入。
        for reduceMotion in [true, false] {
            var incoming = Transaction(animation: Tokens.Motion.standard)
            incoming.disablesAnimations = !reduceMotion
            var observed: Transaction?
            let state = Binding<Bool>(get: { false }, set: { value, transaction in
                XCTAssertTrue(value)
                observed = transaction
            })
            state.wordDetailExpansion(reduceMotion: reduceMotion).transaction(incoming).wrappedValue = true
            XCTAssertNil(observed?.animation)
            XCTAssertEqual(observed?.disablesAnimations, true)
        }
    }

    func testHeaderKeepsNormalPhoneticAndThreeActionsOnOneCompactRow() {
        let header = CompactWordDetailHeader(word: "running", phonetic: "/ˈrʌnɪŋ/") {
            ForEach(["speaker.wave.2.fill", "bookmark", "checkmark"], id: \.self) { symbol in
                NotebookIconButton(symbol: symbol, label: symbol, hint: "", identifier: symbol, action: {})
            }
        }
        let controller = UIHostingController(rootView: header.environment(\.dynamicTypeSize, .large))
        let size = controller.sizeThatFits(in: CGSize(width: 343, height: 1_000))
        XCTAssertLessThanOrEqual(size.width, 343)
        XCTAssertGreaterThanOrEqual(size.height, 92, "大词与 44 点操作行都必须保留")
        XCTAssertLessThan(size.height, 135, "常规音标与操作不能各自占据独立列表行")
    }

    func testContentExpandsForAccessibilityWithoutClippingDefinitions() throws {
        let word = try JSONDecoder().decode(DictionaryWord.self, from: Data(dictionaryFullFixture.utf8))
        let normal = UIHostingController(rootView: DictionaryWordContent(word: word)
            .environment(\.dynamicTypeSize, .large).environment(\.colorScheme, .light))
        let accessible = UIHostingController(rootView: DictionaryWordContent(word: word)
            .environment(\.dynamicTypeSize, .accessibility3).environment(\.colorScheme, .dark))
        let proposed = CGSize(width: 343, height: 10_000)
        let normalSize = normal.sizeThatFits(in: proposed)
        let accessibleSize = accessible.sizeThatFits(in: proposed)
        XCTAssertLessThan(normalSize.height, 800, "常规释义、词形与元数据不能恢复为逐行 44 点的列表")
        XCTAssertGreaterThan(accessibleSize.height, normalSize.height, "紧凑排版不能用固定高度裁切辅助字号")
        XCTAssertLessThanOrEqual(accessibleSize.width, 343)
    }

    func testPrimaryCardAndFormsCardExpandForAccessibilityWithoutClipping() throws {
        let word = try JSONDecoder().decode(DictionaryWord.self, from: Data(dictionaryFullFixture.utf8))
        let cardView = VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            WordDetailPrimaryCard(word: word, isSpeaking: false, onPronounce: {})
            WordDetailFormsCard(forms: word.forms, rawExchange: word.exchange ?? "")
        }
        let normal = UIHostingController(rootView: cardView
            .environment(\.dynamicTypeSize, .large).environment(\.colorScheme, .light))
        let accessible = UIHostingController(rootView: cardView
            .environment(\.dynamicTypeSize, .accessibility3).environment(\.colorScheme, .dark))
        let proposed = CGSize(width: 343, height: 10_000)
        let normalSize = normal.sizeThatFits(in: proposed)
        let accessibleSize = accessible.sizeThatFits(in: proposed)
        XCTAssertGreaterThanOrEqual(normalSize.height, 120, "首屏主卡应完整容纳词头、音标发音按钮与中文核心释义")
        XCTAssertGreaterThan(accessibleSize.height, normalSize.height, "辅助大字号下单词详情卡片应自然增高，不裁切内容")
        XCTAssertLessThanOrEqual(accessibleSize.width, 343)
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

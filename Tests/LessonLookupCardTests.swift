import Foundation
import XCTest
@testable import EnglishLearning

/// 闭包假服务只控制时间与返回值；真实路由另用 URLProtocol 验证，不访问线上词库或音频。
@MainActor
final class LessonLookupCardTests: XCTestCase {
    func testLoadingAndAutomaticCollectionUseAuthoritativeBookmarkAndVersion() async throws {
        let started = expectation(description: "查询已经开始")
        let pending = LookupCardPending<[DictionaryWord]>(started: started)
        let word = try dictionaryWord()
        let row = try notebookWord(status: .mastered, favorite: true, version: 18)
        var collections: [(String, DictionaryLessonSource)] = []
        let model = makeModel(search: { _ in try await pending.wait() },
                              collect: { collections.append(($0, $1)) }, read: { _ in row })
        let task = Task { await model.load(input("running")) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoading)
        XCTAssertNil(model.word)
        XCTAssertNil(model.isFavorite, "未知状态不是未收藏")
        XCTAssertFalse(model.canMutate)
        pending.succeed([word])
        await task.value
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.word?.word, "run", "单词接受服务端还原后的词头")
        XCTAssertEqual(collections.count, 1)
        XCTAssertEqual(collections.first?.0, "101")
        XCTAssertEqual(collections.first?.1, source)
        XCTAssertEqual(model.isFavorite, true)
        XCTAssertTrue(model.isMastered, "自动收藏不能重置已掌握状态")
        XCTAssertEqual(model.notebookWord?.version, 18)
        XCTAssertTrue(model.canMutate)
    }

    func testNewQueryDiscardsUncooperativeOldResponseBeforeCollection() async throws {
        let started = expectation(description: "旧查询开始")
        let pending = LookupCardPending<[DictionaryWord]>(started: started)
        let first = try dictionaryWord(id: "101", word: "old")
        let second = try dictionaryWord(id: "102", word: "new")
        let row = try notebookWord(id: "102")
        var collected: [String] = []
        let model = makeModel(search: { query in query == "old" ? try await pending.wait() : [second] },
                              collect: { id, _ in collected.append(id) }, read: { _ in row })
        let old = Task { await model.load(input("old")) }
        await fulfillment(of: [started], timeout: 2)
        await model.load(input("new"))
        pending.succeed([first])
        await old.value
        XCTAssertEqual(model.input?.query, "new")
        XCTAssertEqual(model.word?.id, "102")
        XCTAssertEqual(collected, ["102"], "已经过期的搜索结果不能再触发自动收藏")
        XCTAssertFalse(model.isLoading)
    }

    func testLateErrorAndCloseCannotReplaceNewContentOrCollect() async throws {
        let started = expectation(description: "待关闭的查询开始")
        let pending = LookupCardPending<[DictionaryWord]>(started: started)
        var collects = 0
        let model = makeModel(search: { _ in try await pending.wait() }, collect: { _, _ in collects += 1 })
        let task = Task { await model.load(input("old")) }
        await fulfillment(of: [started], timeout: 2)
        model.close()
        pending.fail(APIError.invalidResponse)
        await task.value
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.word)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(collects, 0)
    }

    func testStaleNotebookResponseCannotMarkNextSentenceAsCollected() async throws {
        let started = expectation(description: "旧生词本读取开始")
        let pending = LookupCardPending<NotebookWord?>(started: started)
        let word = try dictionaryWord()
        let row = try notebookWord()
        let model = makeModel(search: { _ in [word] }, read: { _ in try await pending.wait() })
        let task = Task { await model.load(input("run")) }
        await fulfillment(of: [started], timeout: 2)
        await model.load(input("A complete sentence.", sentence: true, translation: "完整的句子。"))
        pending.succeed(row)
        await task.value
        XCTAssertEqual(model.input?.kind, .sentence)
        XCTAssertNil(model.word)
        XCTAssertNil(model.notebookWord)
        XCTAssertFalse(model.isUpdatingNotebook)
        XCTAssertEqual(model.translation, "完整的句子。")
    }

    func testSentenceAndBlankNeverSearchCollectOrReadNotebook() async {
        let model = makeModel(search: { _ in XCTFail("整句不查词"); return [] },
                              collect: { _, _ in XCTFail("整句不收藏") },
                              read: { _ in XCTFail("整句不读取生词本"); return nil })
        await model.load(input("The train has left.", sentence: true, translation: "火车已经开走了。"))
        XCTAssertEqual(model.selectedTab, .translation)
        XCTAssertEqual(model.translation, "火车已经开走了。")
        XCTAssertFalse(model.canMutate)
        XCTAssertFalse(model.isLoading)
        await model.load(input(" \n "))
        XCTAssertNil(model.word)
        XCTAssertNil(model.translation)
        XCTAssertFalse(model.isLoading)
    }

    func testQueryKindsKeepHyphenatedWordsAndExplicitSentenceFlag() {
        XCTAssertEqual(input("mother-in-law").kind, .word)
        XCTAssertEqual(input("don't").kind, .word)
        XCTAssertEqual(input("take off").kind, .phrase)
        XCTAssertEqual(input("take\noff").kind, .phrase)
        XCTAssertEqual(input("Stop!", sentence: true).kind, .sentence)
        XCTAssertEqual(LessonLookupCardTab.allCases.map(\.title), ["词条", "音标", "释义", "翻译"])
    }

    func testPhraseAcceptsOnlyExactNormalizedEntryIncludingYoudao() async throws {
        let unrelated = try dictionaryWord(word: "take")
        let exact = try dictionaryWord(id: "102", word: "CAFÉ AU LAIT", origin: "youdao")
        let row = try notebookWord(id: "102")
        var queries: [String] = []
        var collections: [String] = []
        let model = makeModel(search: { queries.append($0); return [unrelated, exact] },
                              collect: { id, _ in collections.append(id) }, read: { _ in row })
        await model.load(input("  cafe\u{301} au lait  ", translation: "这只是原句翻译"))
        XCTAssertEqual(queries, ["cafe\u{301} au lait"], "只发送原词组一次，不拆词、不添加臆测参数")
        XCTAssertEqual(model.word?.id, "102")
        XCTAssertEqual(model.word?.sourceLabel, "有道词典")
        XCTAssertEqual(collections, ["102"])
        XCTAssertEqual(model.translation, "奔跑\n运行", "不能把原句译文冒充词组译文")
    }

    func testPhraseRejectsLemmaOrChangedInternalWhitespaceWithoutCollection() async throws {
        let lemma = try dictionaryWord(word: "take off")
        var collections = 0
        let model = makeModel(search: { _ in [lemma] }, collect: { _, _ in collections += 1 })
        await model.load(input("taking off"))
        XCTAssertNil(model.word)
        await model.load(input("take  off"))
        XCTAssertNil(model.word)
        XCTAssertEqual(collections, 0)
        XCTAssertNil(model.errorMessage, "不精确匹配属于未命中，不伪装成网络失败")
    }

    func testNetworkFailureIsRetryableAndAllDictionaryFieldsSurvive() async throws {
        let value = try dictionaryWord()
        let row = try notebookWord()
        var searches = 0
        let model = makeModel(search: { _ in
            searches += 1
            if searches == 1 { throw APIError.invalidResponse }
            return [value]
        }, read: { _ in row })
        await model.load(input("running"))
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        await model.load(input("running"))
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.word, value)
        XCTAssertEqual(model.word?.phonetic, "rʌn")
        XCTAssertEqual(model.word?.definitionLines, ["move quickly", "operate"])
        XCTAssertEqual(model.word?.translationLines, ["奔跑", "运行"])
        XCTAssertEqual(model.word?.forms.first?.values, ["ran"])
        XCTAssertEqual(model.word?.metadata.count, 8)
    }

    func testCollectionFailureDoesNotClaimBookmarkAndRetriesSameSource() async throws {
        let word = try dictionaryWord()
        let row = try notebookWord()
        var calls = 0
        var sources: [DictionaryLessonSource] = []
        let model = makeModel(search: { _ in [word] }, collect: { _, source in
            calls += 1
            sources.append(source)
            if calls == 1 { throw APIError.invalidResponse }
        }, read: { _ in row })
        await model.load(input("run"))
        XCTAssertNil(model.isFavorite)
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canMutate)
        XCTAssertNotNil(model.notebookError)
        await model.retryNotebook()
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(sources, [source, source])
        XCTAssertEqual(model.isFavorite, true)
        XCTAssertFalse(model.requiresRefresh)
    }

    func testUnknownStateCannotWriteAndRetryDoesNotCollectTwice() async throws {
        let word = try dictionaryWord()
        let row = try notebookWord(status: .mastered)
        var reads = 0
        var collects = 0
        var writes = 0
        let model = makeModel(search: { _ in [word] }, collect: { _, _ in collects += 1 }, read: { _ in
            reads += 1
            if reads == 1 { throw APIError.invalidResponse }
            return row
        }, flag: { _, _ in writes += 1 }, status: { _, _ in
            writes += 1
            return try self.statusResponse()
        })
        await model.load(input("run"))
        XCTAssertNil(model.isFavorite)
        XCTAssertFalse(model.canMutate)
        await model.toggleFavorite()
        await model.markMastered()
        XCTAssertEqual(writes, 0)
        await model.retryNotebook()
        XCTAssertEqual(collects, 1, "读取失败不能重新自动收藏")
        XCTAssertTrue(model.isMastered)
        await model.markMastered()
        XCTAssertEqual(writes, 0, "已掌握词不能重复写入")
    }

    func testFavoriteAndMasterShareOneRowWithoutChangingFSRSFields() async throws {
        let word = try dictionaryWord()
        let row = try notebookWord(status: .paused, version: 27)
        var flags: [NotebookAction] = []
        var sentVersions: [Int64] = []
        let model = makeModel(search: { _ in [word] }, read: { _ in row }, flag: { id, action in
            XCTAssertEqual(id, "101")
            flags.append(action)
        }, status: { current, state in
            sentVersions.append(current.version)
            XCTAssertEqual(state, .mastered)
            XCTAssertFalse(current.favorite, "掌握读取刚刚确认的同一份书签状态")
            return try self.statusResponse(version: 28)
        })
        await model.load(input("run"))
        await model.toggleFavorite()
        XCTAssertEqual(model.isFavorite, false)
        XCTAssertEqual(model.notebookWord?.status, .paused)
        await model.markMastered()
        XCTAssertEqual(sentVersions, [27])
        XCTAssertTrue(model.isMastered)
        XCTAssertEqual(model.notebookWord?.version, 28)
        XCTAssertEqual(model.isFavorite, false)
        await model.toggleFavorite()
        XCTAssertEqual(flags, [.unfavorite, .favorite])
        XCTAssertEqual(model.isFavorite, true)
        XCTAssertTrue(model.isMastered)
        XCTAssertEqual(model.notebookWord?.mistaken, row.mistaken)
        XCTAssertEqual(model.notebookWord?.dueAt, row.dueAt)
        XCTAssertEqual(model.notebookWord?.firstLearnedAt, row.firstLearnedAt)
        XCTAssertEqual(model.notebookWord?.state, row.state)
    }

    func testDuplicateMutationIsBlockedAndLateWriteDoesNotChangeNewInput() async throws {
        let started = expectation(description: "取消收藏开始")
        let pending = LookupCardPending<Bool>(started: started)
        let word = try dictionaryWord()
        let row = try notebookWord()
        var writes = 0
        let model = makeModel(search: { _ in [word] }, read: { _ in row }, flag: { _, _ in
            writes += 1
            _ = try await pending.wait()
        })
        await model.load(input("run"))
        let task = Task { await model.toggleFavorite() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isUpdatingNotebook)
        XCTAssertEqual(model.isFavorite, true, "服务器确认前不能提前翻转书签")
        await model.toggleFavorite()
        XCTAssertEqual(writes, 1)
        await model.load(input("Next sentence.", sentence: true))
        pending.succeed(true)
        await task.value
        XCTAssertNil(model.notebookWord)
        XCTAssertFalse(model.isUpdatingNotebook)
    }

    func testConflictRefreshesVersionAndFailedRefreshBlocksFurtherMutations() async throws {
        let word = try dictionaryWord()
        let old = try notebookWord(version: 7)
        let latest = try notebookWord(version: 9)
        var reads = 0
        var writes = 0
        let model = makeModel(search: { _ in [word] }, read: { _ in
            reads += 1
            if reads > 2 { throw APIError.invalidResponse }
            return reads == 1 ? old : latest
        }, status: { row, _ in
            writes += 1
            XCTAssertEqual(row.version, writes == 1 ? 7 : 9)
            throw APIError.http(statusCode: 409, code: "CARD_VERSION_CONFLICT", message: "卡片已更新")
        })
        await model.load(input("run"))
        await model.markMastered()
        XCTAssertEqual(model.notebookWord?.version, 9)
        XCTAssertTrue(model.canMutate)
        XCTAssertNotNil(model.notebookError)
        await model.markMastered()
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canMutate)
        await model.markMastered()
        XCTAssertEqual(writes, 2)
    }

    func testMissingNotebookRowDoesNotGuessVersionOrMastery() async throws {
        let word = try dictionaryWord()
        let model = makeModel(search: { _ in [word] })
        await model.load(input("run"))
        XCTAssertNil(model.notebookWord)
        XCTAssertNil(model.isFavorite)
        XCTAssertFalse(model.canMutate)
        XCTAssertTrue(model.requiresRefresh)
    }

    func testRealServicesUseExistingSearchCollectionAndNotebookRoutesOnly() async throws {
        // 让目标落在第二页，验证不能因为第一页没有词条就默认未收藏/未掌握。
        // URLProtocol 回调在后台执行；可变服务端状态用锁保护，避免测试本身制造数据竞争。
        let server = LookupCardServerState()
        let harness = try NetworkTestHarness { request in
            let path = try XCTUnwrap(request.url?.path)
            switch (request.httpMethod, path) {
            case ("GET", "/api/v1/words"):
                let query = try wordbookQuery(request)
                XCTAssertEqual(query, ["q": "running", "query": "running"])
                return try wordbookJSON([wordbookWordFixture("101")])
            case ("PUT", "/api/v1/lessons/8/words/101"):
                let body = try JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Int]
                XCTAssertEqual(body, ["contentVersion": 3, "sentenceIndex": 5])
                return MockHTTPResponse(statusCode: 204)
            case ("GET", "/api/v1/me/words"):
                let query = try wordbookQuery(request)
                XCTAssertEqual(query["filter"], "favorite")
                XCTAssertEqual(query["limit"], "50")
                if query["afterId"] == "0" { return try notebookRows([], next: "50") }
                XCTAssertEqual(query["afterId"], "50")
                return try notebookRows([notebookWordFixture("101", version: 7, status: .paused)])
            case ("PATCH", "/api/v1/me/words/101"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Bool])
                XCTAssertEqual(body, ["favorite": false], "PATCH 不带 mistaken 或 FSRS 字段")
                server.recordFlag()
                return MockHTTPResponse(statusCode: 204)
            case ("PUT", "/api/v1/me/words/101/status"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(Set(body.keys), ["status", "expectedVersion"])
                XCTAssertEqual(body["status"] as? String, "mastered")
                XCTAssertEqual(body["expectedVersion"] as? Int, 7)
                return try notebookStatus(.mastered, version: 8)
            default:
                XCTFail("不应请求学习队列、评分或臆造的翻译 API：\(request.httpMethod ?? "") \(path)")
                return MockHTTPResponse(statusCode: 500)
            }
        }
        let model = LessonLookupCardModel(service: DictionaryService(client: wordbookTestClient(harness)))
        await model.load(input("running"))
        XCTAssertEqual(model.isFavorite, true)
        XCTAssertEqual(model.notebookWord?.status, .paused)
        await model.toggleFavorite()
        await model.markMastered()
        XCTAssertEqual(model.isFavorite, false)
        XCTAssertTrue(model.isMastered)
        XCTAssertTrue(server.didUpdateFlag)
        XCTAssertEqual(harness.requests.count, 6)
    }

    func testReloadDoesNotUndoExplicitUnfavoriteAndRetriesKeepOriginalSource() async throws {
        let word = try dictionaryWord()
        let original = try notebookWord()
        var row = original
        var collects = 0
        let model = makeModel(search: { _ in [word] }, collect: { _, _ in collects += 1 },
                              read: { _ in row }, flag: { _, action in row.favorite = action == .favorite })
        await model.load(input("run"))
        await model.toggleFavorite()
        XCTAssertEqual(model.isFavorite, false)
        await model.load(input("run"))
        XCTAssertEqual(collects, 1, "同一来源的查询重试不能撤销用户刚做的取消收藏")
        XCTAssertEqual(model.isFavorite, false)
        XCTAssertEqual(model.notebookWord?.version, original.version)
    }

    func testCloseDiscardsSuccessfulSearchThatIgnoresCancellation() async throws {
        let started = expectation(description: "关闭前搜索已经开始")
        let pending = LookupCardPending<[DictionaryWord]>(started: started)
        let word = try dictionaryWord()
        var collections = 0
        let model = makeModel(search: { _ in try await pending.wait() },
                              collect: { _, _ in collections += 1 })
        let task = Task { await model.load(input("run")) }
        await fulfillment(of: [started], timeout: 2)
        model.close()
        pending.succeed([word])
        await task.value
        XCTAssertNil(model.word)
        XCTAssertNil(model.notebookWord)
        XCTAssertEqual(collections, 0)
    }

    func testOldAccountCannotStartLookupOrAutomaticCollection() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧账号卡片不能借用新账号凭据")
            return MockHTTPResponse(statusCode: 500)
        }
        let client = APIClient(tokenStore: InMemoryTokenStore(token: "lookup-token"), session: harness.session,
                               baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
                               notificationCenter: NotificationCenter(), sessionContext: context)
        let model = LessonLookupCardModel(service: DictionaryService(client: client))
        context.advance()
        await model.load(input("run"))
        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertNil(model.isFavorite)
        XCTAssertFalse(model.isLoading)
    }

    private var source: DictionaryLessonSource {
        DictionaryLessonSource(lessonId: "8", contentVersion: 3, sentenceIndex: 5)
    }

    private func input(_ query: String, sentence: Bool = false, translation: String? = nil) -> LessonLookupCardInput {
        LessonLookupCardInput(query: query, isSentence: sentence, translation: translation, source: source)
    }

    private func makeModel(search: @escaping LessonLookupCardModel.Search,
                           collect: @escaping LessonLookupCardModel.Collect = { _, _ in },
                           read: @escaping LessonLookupCardModel.ReadNotebook = { _ in nil },
                           flag: @escaping LessonLookupCardModel.UpdateFlag = { _, _ in XCTFail("不应修改收藏") },
                           status: @escaping LessonLookupCardModel.UpdateStatus = { _, _ in
                               XCTFail("不应修改掌握状态"); throw APIError.invalidResponse
                           }) -> LessonLookupCardModel {
        LessonLookupCardModel(search: search, collect: collect, readNotebook: read,
                              updateFlag: flag, updateStatus: status)
    }

    private func dictionaryWord(id: String = "101", word: String = "run", origin: String = "ECDICT") throws -> DictionaryWord {
        // 使用完整 JSON DTO，避免新增界面只测试简释而漏掉音标、词形、标签和词频字段。
        let json: [String: Any] = ["id": id, "word": word, "phonetic": "rʌn", "definition": "move quickly\\noperate",
                                   "translation": "奔跑\\n运行", "pos": "v.", "collins": 5, "oxford": 1,
                                   "bnc": 100, "frq": 200, "exchange": "p:ran/d:run/x:unknown",
                                   "tags": "cet4", "source": origin]
        return try JSONDecoder().decode(DictionaryWord.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func notebookWord(id: String = "101", status: NotebookStatus = .active,
                              favorite: Bool = true, version: Int64 = 7) throws -> NotebookWord {
        try JSONDecoder().decode(NotebookWord.self, from: JSONSerialization.data(
            withJSONObject: notebookWordFixture(id, version: version, status: status, favorite: favorite)))
    }

    private func statusResponse(version: Int64 = 8) throws -> NotebookStatusResponse {
        try JSONDecoder().decode(NotebookStatusResponse.self, from: JSONSerialization.data(
            withJSONObject: ["wordId": "101", "status": "mastered", "version": version]))
    }
}

/// 可控 continuation 故意忽略取消，用来证明模型不是只依赖 URLSession 的合作式取消。
@MainActor
private final class LookupCardPending<Value> {
    let started: XCTestExpectation
    private var continuation: CheckedContinuation<Value, Error>?
    init(started: XCTestExpectation) { self.started = started }
    func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            started.fulfill()
        }
    }
    func succeed(_ value: Value) { continuation?.resume(returning: value); continuation = nil }
    func fail(_ error: Error) { continuation?.resume(throwing: error); continuation = nil }
}

/// URLProtocol 的后台回调与主 actor 断言通过锁交接，不共享未同步的可变 Bool。
private final class LookupCardServerState {
    private let lock = NSLock()
    private var flag = false
    func recordFlag() { lock.lock(); defer { lock.unlock() }; flag = true }
    var didUpdateFlag: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

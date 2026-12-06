import Foundation
import XCTest
@testable import EnglishLearning

/// 用 mock 网络穿过真实 APIClient 和 MatchingService，验证取题数量、页面状态与生命周期共同工作。
@MainActor
final class MatchingModelTests: XCTestCase {
    func testDefaultsAndReducedRoundsStartWithActualPairCountAndNotice() async throws {
        for available in [8, 9, 11] {
            let response = try matchingRoundResponse(count: 12, available: available)
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(try matchingQuery(request), ["source": "today", "count": "12"])
                return response
            }
            let clock = MatchingTestClock()
            let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)), now: { clock.time })
            XCTAssertEqual(model.source, .today)
            XCTAssertEqual(model.count, 10)
            XCTAssertNil(model.game)
            model.changeCount(12)
            await model.startRound()
            XCTAssertEqual(model.game?.words.count, available)
            XCTAssertTrue(model.notice?.contains("本局按实际 \(available) 对开始") == true)
            XCTAssertFalse(model.canConfigure)
            XCTAssertFalse(model.isLoading)
            XCTAssertEqual(model.timeText, "00:00")
            clock.time += 2.9
            XCTAssertEqual(model.timeText, "00:02", "题目就绪即开始，不等第一次点击")
            for id in matchingItems(available).map(\.id) {
                model.selectWord(id)
                model.selectMeaning(id)
            }
            XCTAssertEqual(model.game?.isComplete, true, "应按实际题量完成，不能仍等满 12 对")
        }
    }

    func testUnderEightIncludingZeroShowsNoticeWithoutStartingOrCompleting() async throws {
        for available in [0, 1, 7] {
            let response = try matchingRoundResponse(available: available)
            let harness = try NetworkTestHarness { _ in response }
            let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
            await model.startRound()
            XCTAssertNil(model.game)
            XCTAssertTrue(model.notice?.contains("只有 \(available) 个") == true)
            XCTAssertTrue(model.notice?.contains("至少需要 8 个") == true)
            XCTAssertNil(model.errorMessage)
            XCTAssertTrue(model.canConfigure)
            XCTAssertTrue(model.canStart)
            XCTAssertEqual(model.timeText, "00:00")
        }
    }

    func testFullRoundCompletionIsLocalAndFreezesFinalMistakesAndTime() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET", "不应向后端提交成绩")
            return try matchingRoundResponse()
        }
        let clock = MatchingTestClock()
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)), now: { clock.time })
        await model.startRound()
        XCTAssertNil(model.notice)
        model.selectWord("1")
        model.selectMeaning("2")
        XCTAssertEqual(model.game?.mistakes, 1)
        clock.time = 165.8
        for id in matchingItems(10).map(\.id) {
            model.selectMeaning(id)
            model.selectWord(id)
        }
        XCTAssertEqual(model.game?.isComplete, true)
        XCTAssertEqual(model.game?.mistakes, 1)
        XCTAssertEqual(model.timeText, "01:05")
        clock.time = 900
        XCTAssertEqual(model.timeText, "01:05")
        XCTAssertTrue(model.canConfigure)
        XCTAssertEqual(harness.requests.count, 1, "完成、计时及错配只能更改本地状态")
    }

    func testRestartFetchesNewRoundAndClearsAllPriorLocalState() async throws {
        let script = MatchingResponseScript([
            try matchingRoundResponse(available: 8), try matchingRoundResponse(prefix: "200")
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let clock = MatchingTestClock()
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)), now: { clock.time })
        await model.startRound()
        model.selectWord("1")
        model.selectMeaning("2")
        model.selectWord("3")
        model.selectMeaning("3")
        model.selectWord("4")
        clock.time = 200
        await model.startRound()
        XCTAssertEqual(harness.requests.count, 2, "重开必须 GET，不能只把旧题重新洗牌")
        XCTAssertEqual(model.game?.words.count, 10)
        XCTAssertTrue(model.game?.words.allSatisfy { $0.id.hasPrefix("200") } == true)
        XCTAssertEqual(model.game?.mistakes, 0)
        XCTAssertTrue(model.game?.matchedIDs.isEmpty == true)
        XCTAssertNil(model.game?.selectedWordID)
        XCTAssertNil(model.game?.selectedMeaningID)
        XCTAssertNil(model.game?.mismatch)
        XCTAssertNil(model.notice)
        XCTAssertEqual(model.timeText, "00:00")
    }

    func testConfigurationIsLockedDuringPlayAndEndingAllowsChangingIt() async throws {
        let harness = try NetworkTestHarness { _ in try matchingRoundResponse() }
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
        await model.startRound()
        model.changeSource(.favorite)
        model.changeCount(8)
        model.changeBook(nil)
        XCTAssertEqual(model.source, .today)
        XCTAssertEqual(model.count, 10)
        XCTAssertNotNil(model.game)
        model.endRound()
        model.changeSource(.mistaken)
        model.changeCount(11)
        XCTAssertEqual(model.source, .mistaken)
        XCTAssertEqual(model.count, 11)
        XCTAssertNil(model.game)
        model.changeCount(7)
        XCTAssertEqual(model.count, 11)
    }

    func testChangingConfigurationAfterCompletionClearsResult() async throws {
        let harness = try NetworkTestHarness { _ in try matchingRoundResponse() }
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
        await model.startRound()
        for id in matchingItems(10).map(\.id) {
            model.selectWord(id)
            model.selectMeaning(id)
        }
        XCTAssertEqual(model.game?.isComplete, true)
        model.changeCount(12)
        XCTAssertNil(model.game)
        XCTAssertEqual(model.timeText, "00:00")
    }

    func testBookSourceLoadsExistingBooksAndDoesNotLeakBookIDToOtherSources() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/books" {
                return try matchingJSON([["id": "42", "name": "练习词书", "wordCount": 20,
                                          "enabled": false, "newWordPriority": 10]])
            }
            let query = try matchingQuery(request)
            if query["source"] == "book" { XCTAssertEqual(query["bookId"], "42") }
            else { XCTAssertNil(query["bookId"]) }
            return try matchingRoundResponse()
        }
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
        model.changeSource(.book)
        XCTAssertFalse(model.canStart)
        await model.startRound()
        XCTAssertTrue(harness.requests.isEmpty)
        await model.loadBooks()
        XCTAssertEqual(model.bookID, "42")
        XCTAssertTrue(model.canStart)
        await model.startRound()
        XCTAssertNotNil(model.game)
        model.endRound()
        model.changeSource(.favorite)
        await model.startRound()
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertTrue(harness.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testBookListFailureCanRetryAndEmptyBooksCannotStart() async throws {
        let script = MatchingResponseScript([MockHTTPResponse(statusCode: 503), try matchingJSON([] as [[String: Any]])])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
        model.changeSource(.book)
        await model.loadBooks()
        XCTAssertNotNil(model.booksError)
        XCTAssertFalse(model.hasLoadedBooks)
        XCTAssertFalse(model.canStart)
        await model.loadBooks()
        XCTAssertNil(model.booksError)
        XCTAssertTrue(model.hasLoadedBooks)
        XCTAssertTrue(model.books.isEmpty)
        XCTAssertNil(model.bookID)
        model.changeBook("42")
        XCTAssertNil(model.bookID)
        await model.startRound()
        XCTAssertNil(model.game)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testNetworkFailureClearsOldRoundAndExplicitRetryFetchesAgain() async throws {
        let script = MatchingResponseScript([
            try matchingRoundResponse(), MockHTTPResponse(error: URLError(.notConnectedToInternet)),
            try matchingRoundResponse(prefix: "300")
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
        await model.startRound()
        await model.startRound()
        XCTAssertNil(model.game, "取题失败不能复用上一局作为新局")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.canConfigure)
        await model.startRound()
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.game?.words.allSatisfy { $0.id.hasPrefix("300") } == true)
        XCTAssertEqual(harness.requests.count, 3)
    }

    func testInFlightRequestRejectsDoubleStartAndConfigChangesThenCancellationCanRetry() async throws {
        let started = expectation(description: "取题已进入 mock 网络")
        let script = MatchingResponseScript([
            MockHTTPResponse(keepsConnectionOpen: true), try matchingRoundResponse()
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
        let task = Task { await model.startRound() }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoading)
        XCTAssertNil(model.game)
        XCTAssertEqual(model.timeText, "00:00", "网络等待不计入游戏耗时")
        await model.startRound()
        model.changeCount(8)
        model.changeSource(.favorite)
        model.endRound()
        XCTAssertEqual(model.count, 10)
        XCTAssertEqual(model.source, .today)
        XCTAssertEqual(harness.requests.count, 1)
        task.cancel()
        await task.value
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.game)
        await model.startRound()
        XCTAssertNotNil(model.game)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testLateRoundAfterLeavingCannotOverwriteFreshRound() async throws {
        let started = expectation(description: "旧请求正在读取 token")
        let store = MatchingGateTokenStore { started.fulfill() }
        let script = MatchingResponseScript([
            try matchingRoundResponse(prefix: "200"), try matchingRoundResponse(prefix: "100")
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let context = SessionContext()
        let client = APIClient(tokenStore: store, session: harness.session,
                               baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
                               sessionContext: context)
        let model = MatchingModel(service: MatchingService(client: client), sessionContext: context)
        let oldTask = Task { await model.startRound() }
        defer { oldTask.cancel(); Task { await store.release() } }
        await fulfillment(of: [started], timeout: 2)
        model.leave()
        XCTAssertNil(model.game)
        XCTAssertFalse(model.isLoading)
        await model.startRound()
        XCTAssertTrue(model.game?.words.allSatisfy { $0.id.hasPrefix("200") } == true)
        // 不取消旧任务，让它真的收到旧响应，从而验证代次保护，而非只验证 Task 的取消标记。
        await store.release()
        await oldTask.value
        XCTAssertTrue(model.game?.words.allSatisfy { $0.id.hasPrefix("200") } == true)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testNewBookLoadSupersedesOldLoadWithoutLosingSelection() async throws {
        let started = expectation(description: "旧词书列表正在读取 token")
        let store = MatchingGateTokenStore { started.fulfill() }
        let script = MatchingResponseScript([
            try matchingJSON([["id": "42", "name": "新列表", "wordCount": 20, "enabled": false, "newWordPriority": 10]]),
            try matchingJSON([["id": "99", "name": "旧列表", "wordCount": 30, "enabled": false, "newWordPriority": 10]])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let context = SessionContext()
        let client = APIClient(tokenStore: store, session: harness.session,
                               baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
                               sessionContext: context)
        let model = MatchingModel(service: MatchingService(client: client), sessionContext: context)
        model.changeSource(.book)
        let oldTask = Task { await model.loadBooks() }
        defer { oldTask.cancel(); Task { await store.release() } }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoadingBooks)
        // 模拟快速切换来源后再次触发加载，不能被旧请求的 loading 标志永久挡住。
        await model.loadBooks()
        XCTAssertEqual(model.bookID, "42")
        XCTAssertFalse(model.isLoadingBooks)
        await store.release()
        await oldTask.value
        XCTAssertEqual(model.books.map(\.id), ["42"])
        XCTAssertEqual(model.bookID, "42")
        model.leave()
        XCTAssertTrue(model.books.isEmpty)
        XCTAssertNil(model.bookID)
        XCTAssertFalse(model.hasLoadedBooks)
    }

    func testAlreadyCancelledStartCannotEraseAnExistingRound() async throws {
        let harness = try NetworkTestHarness { _ in try matchingRoundResponse() }
        let model = MatchingModel(service: MatchingService(client: matchingTestClient(harness)))
        await model.startRound()
        model.selectWord("1")
        let original = model.game
        let task = Task {
            // 不依赖调度先后，在进入模型前明确取消自身，重现点按钮后立即离页的边界。
            withUnsafeCurrentTask { $0?.cancel() }
            await model.startRound()
        }
        await task.value
        XCTAssertEqual(model.game, original)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testAccountChangeClearsLocalGameAndNewModelFetchesNewQuestions() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { request in
            let isNew = request.value(forHTTPHeaderField: "Authorization") == "Bearer account-b"
            return try matchingRoundResponse(prefix: isNew ? "200" : "100")
        }
        let client = matchingTestClient(harness, context: context, store: store)
        let old = MatchingModel(service: MatchingService(client: client), sessionContext: context)
        await old.startRound()
        XCTAssertNotNil(old.game)
        context.advance()
        await store.setToken("account-b")
        old.selectWord("1001")
        XCTAssertNil(old.game)
        XCTAssertTrue(old.books.isEmpty)
        await old.startRound()
        XCTAssertEqual(harness.requests.count, 1)
        let new = MatchingModel(service: MatchingService(client: client), sessionContext: context)
        XCTAssertNil(new.game)
        await new.startRound()
        XCTAssertTrue(new.game?.words.allSatisfy { $0.id.hasPrefix("200") } == true)
        XCTAssertEqual(harness.requests.count, 2)
    }
}

/// 第一次读 token 可手动放行，后续读取正常返回；用于确定性模拟“旧请求晚于新请求完成”。
private actor MatchingGateTokenStore: TokenStore {
    private var isFirst = true
    private var continuation: CheckedContinuation<String?, Never>?
    private var released = false
    private let onFirstRead: () -> Void

    init(onFirstRead: @escaping () -> Void) { self.onFirstRead = onFirstRead }

    func accessToken() async -> String? {
        guard isFirst else { return "matching-test-token" }
        isFirst = false
        if released { return "matching-test-token" }
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            onFirstRead()
        }
    }

    func release() {
        released = true
        continuation?.resume(returning: "matching-test-token")
        continuation = nil
    }
}

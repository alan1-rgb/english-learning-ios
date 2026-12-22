import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class DictionarySearchTests: XCTestCase {
    func testDebounceOnlySendsLastInputAfterClockIsReleased() async throws {
        let clock = DictionaryTestGate()
        let waiting = expectation(description: "三次输入都进入防抖等待")
        waiting.expectedFulfillmentCount = 3
        clock.onWait = { waiting.fulfill() }
        var queries: [String] = []
        let model = DictionarySearchModel(fetch: { queries.append($0); return [] }, debounce: clock.wait)
        let first = Task { await model.search("r") }
        // 分别等到任务真正进入等待点再输入，避免测试自身的调度顺序成为隐含条件。
        try await clock.waitForCount(1)
        let second = Task { await model.search("ru") }
        try await clock.waitForCount(2)
        let last = Task { await model.search(" running ") }
        await fulfillment(of: [waiting], timeout: 2)
        XCTAssertTrue(queries.isEmpty, "防抖到期前不能发 HTTP 请求")
        XCTAssertEqual(model.phase, .waiting)
        clock.releaseAll()
        await first.value
        await second.value
        await last.value
        XCTAssertEqual(queries, ["running"], "客户端不能自行把 running 还原为 run")
        XCTAssertEqual(model.phase, .empty)
    }

    func testClearingQueryInvalidatesPendingDebounceWithoutRequest() async throws {
        let clock = DictionaryTestGate()
        let model = DictionarySearchModel(fetch: { _ in XCTFail("清空后不应请求"); return [] }, debounce: clock.wait)
        let pending = Task { await model.search("word") }
        try await clock.waitForCount(1)
        await model.search(" \n\t ")
        clock.releaseAll()
        await pending.value
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.results.isEmpty)
    }

    func testLateResponseCannotReplaceNewResults() async throws {
        let response = DictionaryTestGate()
        let oldWord = try dictionaryTestWord(id: "1", word: "old")
        let newWord = try dictionaryTestWord(id: "2", word: "new")
        let model = DictionarySearchModel(fetch: { query in
            if query == "old" { try await response.wait(); return [oldWord] }
            return [newWord]
        }, debounce: {})
        let old = Task { await model.search("old") }
        try await response.waitForCount(1)
        await model.search("new")
        response.releaseAll()
        await old.value
        XCTAssertEqual(model.results.map(\.word), ["new"])
        XCTAssertEqual(model.phase, .results)
    }

    func testFailureAndRetryAreDistinctFromNoResults() async throws {
        var fail = true
        let word = try dictionaryTestWord()
        let model = DictionarySearchModel(fetch: { _ in
            if fail { throw URLError(.notConnectedToInternet) }
            return [word]
        }, debounce: {})
        await model.search("run")
        XCTAssertEqual(model.phase, .failed)
        XCTAssertTrue(model.results.isEmpty)
        fail = false
        await model.search("run")
        XCTAssertEqual(model.phase, .results)
        XCTAssertEqual(model.results.first?.id, word.id)
    }

    func testCancelledTaskAndLeavingPageDoNotPublishFailureOrResults() async throws {
        for leavePage in [false, true] {
            let clock = DictionaryTestGate()
            let model = DictionarySearchModel(fetch: { _ in XCTFail("取消后不能请求"); return [] }, debounce: clock.wait)
            let task = Task { await model.search("run") }
            try await clock.waitForCount(1)
            if leavePage { model.cancel() } else { task.cancel() }
            clock.releaseAll()
            await task.value
            XCTAssertEqual(model.phase, .idle)
            XCTAssertTrue(model.results.isEmpty)
        }
    }
}

/// 故意忽略 Task.cancel 的假时钟，验证业务代次检查也能挡住不合作的底层任务。
/// 等待使用 XCTest 的真实超时；超时既抛错终止测试，又打开闸门，迟到任务也不会悬挂。
@MainActor
final class DictionaryTestGate {
    var onWait: (() -> Void)?
    private var continuations: [CheckedContinuation<Void, Error>] = []
    private var observers: [(target: Int, expectation: XCTestExpectation)] = []
    private var released = false
    private(set) var count = 0

    func wait() async throws {
        guard !released else { return }
        try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
            count += 1
            let ready = observers.filter { count >= $0.target }
            observers.removeAll { count >= $0.target }
            ready.forEach { $0.expectation.fulfill() }
            onWait?()
        }
    }

    func waitForCount(_ target: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        // 调用方通常在 @MainActor 上刚创建 `Task { ... }` 就立刻调用 waitForCount。
        // 先协作式让出若干个主线程调度拍，让已排队的内存异步任务直接推进到 gate.wait()，
        // 避免在 CI 虚拟机偶发主线程卡顿时被 XCTWaiter 的壁钟计时器抢先误判超时；
        // 若让出调度拍后仍未到达挂起点，继续保留原 2 秒 XCTWaiter 兜底以捕获真实逻辑缺陷。
        for _ in 0..<8 {
            if count >= target { return }
            await Task.yield()
        }
        guard count < target else { return }
        let expectation = XCTestExpectation(description: "等待第 \(target) 个测试任务进入挂起点")
        observers.append((target, expectation))
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 2)
        guard result == .completed else {
            observers.removeAll { $0.expectation === expectation }
            releaseAll()
            XCTFail("等待测试任务进入挂起点超时", file: file, line: line)
            throw URLError(.timedOut)
        }
    }

    func releaseAll() {
        // 打开状态是永久的：先释放后到达的任务也会立即返回，而不只是释放当前登记的任务。
        released = true
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume() }
    }
}

/// JSON 夹具走真实 Decodable，不为测试另造一个与线上字段脱节的初始化方法。
func dictionaryTestWord(id: String = "9223372036854775806", word: String = "run") throws -> DictionaryWord {
    let data = try JSONSerialization.data(withJSONObject: ["id": id, "word": word])
    return try JSONDecoder().decode(DictionaryWord.self, from: data)
}

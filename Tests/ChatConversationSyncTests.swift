import Foundation
import XCTest
@testable import EnglishLearning

final class ChatConversationEventTests: XCTestCase {
    func testDecodesLifecycleDeltaResetAndLargeSequence() throws {
        let seq: Int64 = 9_007_199_254_740_990
        guard case .ready(let cursor, let reset) = try ChatConversationEvent.parse(chatSyncReady(seq)) else {
            return XCTFail("ready 必须保留服务端水位和 reset")
        }
        XCTAssertEqual(cursor, seq)
        XCTAssertTrue(reset)
        for status in ["pending", "completed", "failed"] {
            guard case .turn(let value, let turn) = try ChatConversationEvent.parse(chatSyncTurn(seq, status: status)) else {
                return XCTFail("应解析轮次状态事件")
            }
            XCTAssertEqual(value, seq)
            XCTAssertEqual(turn.status.rawValue, status)
        }
        for text in ["Hello 😀 café", ""] {
            guard case .delta(let value, let id, let actual) = try ChatConversationEvent.parse(chatSyncDelta(seq, text: text)) else {
                return XCTFail("应解析正文或空字符串重置")
            }
            XCTAssertEqual(value, seq)
            XCTAssertEqual(id, "1")
            XCTAssertEqual(actual, text)
        }
    }

    func testRejectsMalformedSequenceStatusAndWrongProtocol() throws {
        let bad = try [
            chatSyncEvent("ready", ["seq": -1, "reset": true]),
            chatSyncEvent("ready", ["seq": 1]),
            chatSyncEvent("ready", ["seq": 9_007_199_254_740_992 as Int64, "reset": true]),
            chatSyncEvent("turn-delta", ["seq": 1.5, "turnId": "1", "text": "x"]),
            chatSyncEvent("turn-delta", ["seq": 0, "turnId": "1", "text": "x"]),
            chatSyncEvent("turn-delta", ["seq": 1, "turnId": "", "text": "x"]),
            chatSyncEvent("turn-delta", ["seq": 1, "turnId": "1", "text": NSNull()]),
            chatSyncEvent("turn-completed", ["seq": 1, "turn": chatTurnFixture(status: "pending")]),
            chatSyncEvent("delta", ["text": "发送流不是订阅流"]),
            SSEEvent(event: "ready", data: "{")
        ]
        for event in bad { XCTAssertThrowsError(try ChatConversationEvent.parse(event)) }
    }

    func testMergesTurnsByIDWithoutRegressingAndSortsLargeNumericIDs() throws {
        let first = try chatSyncDetail([chatTurnFixture(id: "10", status: "pending"),
                                       chatTurnFixture(id: "9007199254740993")])
        let next = try chatSyncDetail([chatTurnFixture(id: "2"), chatTurnFixture(id: "10", status: "failed"),
                                      chatTurnFixture(id: "9007199254740993", status: "pending")])
        let merged = first.merging(next).merging(next)
        XCTAssertEqual(merged.turns.map(\.id), ["2", "10", "9007199254740993"])
        XCTAssertEqual(merged.turns.map(\.status), [.completed, .failed, .completed])
        let completed = merged.merging(try chatSyncDetail([chatTurnFixture(id: "10")]))
        XCTAssertEqual(completed.merging(first).turns.map(\.status), [.completed, .completed, .completed])
    }
}

@MainActor
final class ChatConversationSyncTests: XCTestCase {
    func testAppliesOrderedDeltasAndSkipsDuplicateOrOldSequences() async throws {
        let done = expectation(description: "按顺序消费三个新事件")
        let driver = try ChatSyncDriver()
        let events = try [chatSyncReady(100), chatSyncTurn(101, status: "pending"),
                          chatSyncTurn(101, status: "pending"), chatSyncTurn(99),
                          chatSyncDelta(102, text: "Hello"), chatSyncTurn(103)]
        driver.onConnect = { _ in driver.emit(events) }
        let sync = driver.makeSync()
        defer { sync.stop() }
        var applied: [Int64] = []
        sync.onEvent = { event in
            applied.append(event.sequence)
            if applied.count == 3 { done.fulfill() }
        }
        sync.start()
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(applied, [101, 102, 103])
        XCTAssertEqual(sync.lastSeq, 103)
        XCTAssertEqual(driver.fetchCount, 1)
        XCTAssertEqual(driver.connections.count, 1, "重复激活不新建订阅")
        XCTAssertNil(driver.cursors.first!)
    }

    func testReconnectKeepsAppliedCursorAndReadyDoesNotSkipReplay() async throws {
        let done = expectation(description: "旧重放与缺口都已处理")
        let driver = try ChatSyncDriver()
        let first = try [chatSyncReady(100), chatSyncTurn(101, status: "pending")]
        let second = try [chatSyncReady(105, reset: false), chatSyncDelta(102, text: "Hi"), chatSyncTurn(105)]
        driver.onConnect = { number in driver.emit(number == 1 ? first : second, finish: number == 1) }
        var delays: [UInt64] = []
        let sync = driver.makeSync(sleep: { delays.append($0) })
        defer { sync.stop() }
        var applied: [Int64] = []
        sync.onEvent = { event in
            applied.append(event.sequence)
            if event.sequence == 105 { done.fulfill() }
        }
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(driver.cursors.count, 2)
        XCTAssertEqual(driver.cursors[1], 101, "续传用已消费序号，不能使用 ready 的更高水位")
        XCTAssertEqual(applied, [101, 102, 105])
        XCTAssertEqual(driver.fetchCount, 3, "首次 ready、重连 ready、seq 缺口各全量对齐一次")
        XCTAssertEqual(delays, [1_000_000_000])
        XCTAssertEqual(sync.lastSeq, 105)
    }

    func testGapFetchFailureKeepsCursorUntilSuccessfulAlignment() async throws {
        let done = expectation(description: "缺口恢复成功")
        let driver = try ChatSyncDriver()
        let first = try [chatSyncReady(100), chatSyncTurn(101, status: "pending"), chatSyncTurn(103)]
        let second = try [chatSyncReady(103, reset: false), chatSyncTurn(103)]
        driver.onConnect = { number in driver.emit(number == 1 ? first : second) }
        driver.onFetch = { number in
            if number == 2 { throw APIError.network(URLError(.notConnectedToInternet)) }
            return driver.initial
        }
        let sync = driver.makeSync(sleep: { _ in })
        defer { sync.stop() }
        var applied: [Int64] = []
        sync.onEvent = { event in
            applied.append(event.sequence)
            if event.sequence == 103 { done.fulfill() }
        }
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(driver.cursors[1], 101, "失败的 GET 不能提前确认 103")
        XCTAssertEqual(applied, [101, 103])
        XCTAssertEqual(driver.fetchCount, 4)
        XCTAssertEqual(sync.lastSeq, 103)
    }

    func testWindowResetFetchesFullDetailAndAcceptsLowerServerEpoch() async throws {
        // 64 条窗口失效和服务端重启都由 reset 决定，不能用 seq 差值猜测窗口长度。
        for newSeq in [Int64(10_000), Int64(50)] {
            let aligned = expectation(description: "重建游标 \(newSeq)")
            let driver = try ChatSyncDriver()
            let first = try [chatSyncReady(100), chatSyncTurn(101)]
            let second = try [chatSyncReady(newSeq)]
            driver.onConnect = { number in driver.emit(number == 1 ? first : second, finish: number == 1) }
            let sync = driver.makeSync(sleep: { _ in })
            defer { sync.stop() }
            sync.onSnapshot = { _ in if driver.fetchCount == 2 { aligned.fulfill() } }
            sync.start()
            await fulfillment(of: [aligned], timeout: 2)
            XCTAssertEqual(driver.cursors[1], 101)
            XCTAssertEqual(driver.fetchCount, 2)
            XCTAssertEqual(sync.lastSeq, newSeq)
        }
    }

    func testEventsWaitForInitialSnapshotAndAreNotLostDuringGET() async throws {
        let fetching = expectation(description: "详情正在读取")
        let consumed = expectation(description: "缓冲事件已合并")
        let driver = try ChatSyncDriver()
        var pending: CheckedContinuation<ChatConversationDetail, Error>?
        driver.onFetch = { _ in
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                fetching.fulfill()
            }
        }
        let events = try [chatSyncReady(100), chatSyncTurn(101, status: "pending"), chatSyncTurn(102)]
        driver.onConnect = { _ in driver.emit(events) }
        let sync = driver.makeSync()
        defer { sync.stop() }
        var applied: [Int64] = []
        sync.onEvent = { event in
            applied.append(event.sequence)
            if event.sequence == 102 { consumed.fulfill() }
        }
        sync.start()
        await fulfillment(of: [fetching], timeout: 2)
        XCTAssertTrue(applied.isEmpty)
        XCTAssertNil(sync.lastSeq)
        try XCTUnwrap(pending).resume(returning: driver.initial)
        await fulfillment(of: [consumed], timeout: 2)
        XCTAssertEqual(applied, [101, 102])
        XCTAssertEqual(sync.lastSeq, 102)
    }

    func testBackoffDoublesCapsAtThirtySecondsAndStopCancelsWait() async throws {
        let waiting = expectation(description: "退避达到上限")
        let cancelled = expectation(description: "离页取消退避")
        let driver = try ChatSyncDriver()
        let events = try [chatSyncReady(100)]
        driver.onConnect = { _ in driver.emit(events, finish: true) }
        var delays: [UInt64] = []
        let sync = driver.makeSync(sleep: { delay in
            delays.append(delay)
            if delays.count == 7 {
                waiting.fulfill()
                do { try await Task.sleep(nanoseconds: 60_000_000_000) }
                catch { cancelled.fulfill(); throw error }
            }
        })
        sync.start()
        await fulfillment(of: [waiting], timeout: 2)
        sync.stop()
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertEqual(delays, [1, 2, 4, 8, 16, 30, 30].map { UInt64($0) * 1_000_000_000 })
        XCTAssertEqual(driver.connections.count, 7, "已取消的等待不能发出第八个请求")
    }

    func testStopCancelsOpenStreamAndRestartResumesWithoutLateEvents() async throws {
        let first = expectation(description: "首条消息已应用")
        let stopped = expectation(description: "订阅已取消")
        let restored = expectation(description: "前台续传已恢复")
        let driver = try ChatSyncDriver()
        let initial = try [chatSyncReady(100), chatSyncTurn(101)]
        let resumed = try [chatSyncReady(101, reset: false)]
        driver.onConnect = { number in driver.emit(number == 1 ? initial : resumed) }
        driver.onStop = { stopped.fulfill() }
        let sync = driver.makeSync()
        defer { sync.stop() }
        var applied: [Int64] = []
        sync.onEvent = { event in applied.append(event.sequence); first.fulfill() }
        sync.onSnapshot = { _ in if driver.fetchCount == 2 { restored.fulfill() } }
        sync.start()
        await fulfillment(of: [first], timeout: 2)
        sync.stop()
        await fulfillment(of: [stopped], timeout: 2)
        driver.onStop = nil
        driver.emit(try [chatSyncTurn(102)], connection: 0)
        sync.start()
        await fulfillment(of: [restored], timeout: 2)
        XCTAssertEqual(applied, [101])
        XCTAssertEqual(driver.cursors[1], 101)
        XCTAssertEqual(sync.lastSeq, 101)
    }

    func testCancelledSnapshotCannotOverwriteNewConnectionOrCursor() async throws {
        let fetching = expectation(description: "旧 GET 已发出")
        let current = expectation(description: "新连接已对齐")
        let oldConnectionStopped = expectation(description: "GET 挂起期间也已关闭旧 SSE")
        let driver = try ChatSyncDriver()
        var pending: CheckedContinuation<ChatConversationDetail, Error>?
        driver.onFetch = { count in
            if count == 1 {
                let value: ChatConversationDetail = try await withCheckedThrowingContinuation { continuation in
                    pending = continuation
                    fetching.fulfill()
                }
                return value
            }
            return driver.initial
        }
        let first = try [chatSyncReady(100)]
        let second = try [chatSyncReady(200)]
        driver.onConnect = { number in driver.emit(number == 1 ? first : second) }
        let sync = driver.makeSync()
        defer { sync.stop() }
        var snapshots = 0
        sync.onSnapshot = { _ in snapshots += 1; current.fulfill() }
        driver.onStop = { oldConnectionStopped.fulfill() }
        sync.start()
        await fulfillment(of: [fetching], timeout: 2)
        let oldTask = sync.stop()
        await fulfillment(of: [oldConnectionStopped], timeout: 2)
        driver.onStop = nil
        sync.start()
        await fulfillment(of: [current], timeout: 2)
        try XCTUnwrap(pending).resume(returning: driver.initial)
        // 等到被测同步器处理完旧结果再断言，不能只等待 fetch 即将返回的通知。
        await oldTask?.value
        XCTAssertEqual(snapshots, 1)
        XCTAssertEqual(sync.lastSeq, 200)
    }

    func testMalformedEventReconnectsFromLastValidSequence() async throws {
        let done = expectation(description: "损坏事件后续传")
        let driver = try ChatSyncDriver()
        let first = try [chatSyncReady(100), chatSyncTurn(101), SSEEvent(event: "turn-delta", data: "{")]
        let second = try [chatSyncReady(102, reset: false), chatSyncTurn(102)]
        driver.onConnect = { number in driver.emit(number == 1 ? first : second) }
        let sync = driver.makeSync(sleep: { _ in })
        defer { sync.stop() }
        sync.onEvent = { if $0.sequence == 102 { done.fulfill() } }
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(driver.cursors[1], 101)
        XCTAssertEqual(sync.lastSeq, 102)
    }

    func testAuthenticationAndMissingConversationStopReconnect() async throws {
        for status in [400, 401, 403, 404] {
            let stopped = expectation(description: "停止不可恢复的 HTTP \(status)")
            let driver = try ChatSyncDriver()
            driver.onConnect = { _ in driver.fail(.http(statusCode: status, code: nil, message: nil)) }
            let sync = driver.makeSync(sleep: { _ in XCTFail("权限或会话失效不应自动重连") })
            sync.onNotice = { if $0 != nil { stopped.fulfill() } }
            sync.start()
            await fulfillment(of: [stopped], timeout: 2)
            sync.stop()
            XCTAssertEqual(driver.connections.count, 1)
            XCTAssertEqual(driver.fetchCount, 0)
        }
    }
}

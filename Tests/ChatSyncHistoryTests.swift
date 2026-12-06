import Combine
import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class ChatSyncHistoryTests: XCTestCase {
    func testRemoteTurnDeltaResetRetryAndTerminalDeduplication() async throws {
        let done = expectation(description: "远端全部事件已处理")
        let driver = try ChatSyncDriver()
        let events = try [
            chatSyncReady(100), chatSyncTurn(101, status: "pending"),
            chatSyncDelta(102, text: "Old"), chatSyncDelta(102, text: "Old"),
            chatSyncDelta(103, text: ""), chatSyncDelta(104, text: "New"),
            chatSyncTurn(105, status: "failed"), chatSyncDelta(106, text: "Retry"),
            chatSyncTurn(107), chatSyncTurn(108, status: "pending"),
            chatSyncDelta(109, text: "不能追加到完成态")
        ]
        driver.onConnect = { _ in driver.emit(events) }
        let sync = driver.makeSync()
        let harness = try historyHarness()
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness), synchronization: sync)
        defer { model.deactivate() }
        let apply = sync.onEvent
        sync.onEvent = { event in apply(event); if event.sequence == 109 { done.fulfill() } }
        var snapshots: [[ChatTurnState]] = []
        let observation = model.$turns.sink { snapshots.append($0) }
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        withExtendedLifetime(observation) {}
        XCTAssertTrue(snapshots.contains { $0.first?.reply == "Old" && $0.first?.status == .streaming })
        XCTAssertFalse(snapshots.contains { $0.first?.reply == "OldOld" })
        XCTAssertTrue(snapshots.contains { $0.first?.reply == "New" })
        XCTAssertTrue(snapshots.contains { $0.first?.status == .failed && $0.first?.reply == "" })
        XCTAssertTrue(snapshots.contains { $0.first?.reply == "Retry" && $0.first?.status == .streaming })
        XCTAssertTrue(snapshots.allSatisfy { $0.count <= 1 })
        XCTAssertEqual(model.turns.first?.reply, "How do you make it?")
        XCTAssertEqual(model.turns.first?.status, .done)
        XCTAssertEqual(model.conversation?.turns.count, 1)
        XCTAssertFalse(model.reading.isReading, "远端事件不能自动启动朗读")
    }

    func testStaleGETDoesNotDropNewTurnOrRegressFinalReplyAndExpansion() async throws {
        let done = expectation(description: "新轮次完成")
        let driver = try ChatSyncDriver([chatTurnFixture(id: "1", status: "pending")])
        let events = try [chatSyncReady(100), chatSyncTurn(101), chatSyncTurn(102, id: "2")]
        driver.onConnect = { _ in driver.emit(events) }
        let sync = driver.makeSync()
        let harness = try historyHarness(turns: [chatTurnFixture(id: "1", status: "pending")])
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness), synchronization: sync)
        defer { model.deactivate() }
        let observation = chatSyncObserve(model, expectation: done) { $0.count == 2 && $0.last?.status == .done }
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        model.toggleSuggestions(id: "1")
        model.draft = "下一条草稿"
        await model.load()
        withExtendedLifetime(observation) {}
        XCTAssertEqual(model.turns.map(\.serverID), ["1", "2"])
        XCTAssertEqual(model.turns.map(\.status), [.done, .done])
        XCTAssertTrue(try XCTUnwrap(model.turns.first).showsSuggestions)
        XCTAssertEqual(model.draft, "下一条草稿")
    }

    func testGapReloadClearsIncompletePreviewAndAlignsMissingTurn() async throws {
        let done = expectation(description: "缺口后恢复完整状态")
        let driver = try ChatSyncDriver([chatTurnFixture(id: "1", status: "pending")])
        driver.onFetch = { count in
            if count == 1 { return driver.initial }
            return try chatSyncDetail([chatTurnFixture(id: "1"), chatTurnFixture(id: "2", status: "pending")])
        }
        let events = try [chatSyncReady(100), chatSyncDelta(101, text: "残缺预览"),
                          chatSyncDelta(105, id: "2", text: "另一设备的新轮次")]
        driver.onConnect = { _ in driver.emit(events) }
        let sync = driver.makeSync()
        let harness = try historyHarness()
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness), synchronization: sync)
        defer { model.deactivate() }
        let observation = chatSyncObserve(model, expectation: done) { $0.last?.reply == "另一设备的新轮次" }
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        withExtendedLifetime(observation) {}
        XCTAssertEqual(driver.fetchCount, 2)
        XCTAssertEqual(model.turns.count, 2)
        XCTAssertEqual(model.turns[0].status, .done)
        XCTAssertEqual(model.turns[0].reply, "How do you make it?")
        XCTAssertEqual(model.turns[1].serverID, "2")
        XCTAssertEqual(model.turns[1].status, .streaming)
        XCTAssertEqual(sync.lastSeq, 105)
    }

    func testReconnectDiscardsOldRemotePreviewBecauseDeltaIsNotReplayed() async throws {
        let done = expectation(description: "重连后只显示新的临时片段")
        let driver = try ChatSyncDriver([chatTurnFixture(id: "1", status: "pending")])
        let first = try [chatSyncReady(100), chatSyncDelta(101, text: "旧片段")]
        let second = try [chatSyncReady(101, reset: false), chatSyncDelta(102, text: "新片段")]
        driver.onConnect = { number in driver.emit(number == 1 ? first : second, finish: number == 1) }
        let sync = driver.makeSync(sleep: { _ in })
        let harness = try historyHarness()
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness), synchronization: sync)
        defer { model.deactivate() }
        let observation = chatSyncObserve(model, expectation: done) { $0.first?.reply == "新片段" }
        sync.start()
        await fulfillment(of: [done], timeout: 2)
        withExtendedLifetime(observation) {}
        XCTAssertEqual(model.turns.first?.reply, "新片段")
        XCTAssertEqual(driver.cursors[1], 101)
        XCTAssertEqual(driver.fetchCount, 2)
    }

    func testOwnResultAndSubscriptionUseOneTurnAndStableLocalIdentity() async throws {
        let aligned = expectation(description: "初始订阅对齐")
        let echoed = expectation(description: "本端轮次通知已去重")
        let driver = try ChatSyncDriver()
        let ready = try chatSyncReady(100)
        driver.onConnect = { _ in driver.emit([ready]) }
        let sync = driver.makeSync()
        let result = try chatSyncEvent("result", chatDetailFixture(turns: [chatTurnFixture(id: "1")]))
        let harness = try historyHarness(post: result)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness), synchronization: sync)
        defer { model.deactivate() }
        let snapshot = sync.onSnapshot
        sync.onSnapshot = { detail in snapshot(detail); aligned.fulfill() }
        let apply = sync.onEvent
        sync.onEvent = { event in apply(event); if event.sequence == 103 { echoed.fulfill() } }
        sync.start()
        await fulfillment(of: [aligned], timeout: 2)
        await model.refreshCapabilities()
        model.draft = "I like coffee."
        await model.send()
        let localID = try XCTUnwrap(model.turns.first?.id)
        XCTAssertTrue(localID.hasPrefix("local-"))
        model.toggleSuggestions(id: localID)
        driver.emit(try [chatSyncTurn(101, status: "pending"), chatSyncTurn(102), chatSyncDelta(103, text: "重复正文")])
        await fulfillment(of: [echoed], timeout: 2)
        XCTAssertEqual(model.turns.count, 1)
        XCTAssertEqual(model.turns.first?.id, localID)
        XCTAssertEqual(model.turns.first?.serverID, "1")
        XCTAssertEqual(model.turns.first?.reply, "How do you make it?")
        XCTAssertEqual(model.turns.first?.status, .done)
        XCTAssertTrue(try XCTUnwrap(model.turns.first).showsSuggestions)
    }

    func testSubscriptionDuringOwnSendPreservesPreviewAndUnconfirmedKey() async throws {
        let aligned = expectation(description: "订阅已对齐")
        let preview = expectation(description: "本端 POST 已开始预览")
        let echoed = expectation(description: "发送期间已收到订阅通知")
        let driver = try ChatSyncDriver()
        let ready = try chatSyncReady(100)
        driver.onConnect = { _ in driver.emit([ready]) }
        let sync = driver.makeSync()
        let delta = try chatSyncEvent("delta", ["text": #"{"reply":"Local preview"#])
        let harness = try historyHarness(post: delta, keepsOpen: true)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness), synchronization: sync)
        defer { model.deactivate() }
        let snapshot = sync.onSnapshot
        sync.onSnapshot = { detail in snapshot(detail); aligned.fulfill() }
        let apply = sync.onEvent
        sync.onEvent = { event in apply(event); if event.sequence == 103 { echoed.fulfill() } }
        sync.start()
        await fulfillment(of: [aligned], timeout: 2)
        await model.refreshCapabilities()
        model.draft = "I like coffee."
        let observation = chatSyncObserve(model, expectation: preview) { $0.first?.reply == "Local preview" }
        let send = Task { await model.send() }
        defer { send.cancel() }
        await fulfillment(of: [preview], timeout: 2)
        let localID = try XCTUnwrap(model.turns.first?.id)
        let key = try XCTUnwrap(model.turns.first?.idempotencyKey)
        driver.emit(try [chatSyncTurn(101, status: "pending"), chatSyncDelta(102, text: "Local preview"), chatSyncTurn(103)])
        await fulfillment(of: [echoed], timeout: 2)
        withExtendedLifetime(observation) {}
        XCTAssertEqual(model.turns.count, 1, "created/completed 先于 POST result 也只有一个展示气泡")
        XCTAssertEqual(model.turns.first?.id, localID)
        XCTAssertEqual(model.turns.first?.reply, "Local preview")
        XCTAssertEqual(model.turns.first?.idempotencyKey, key, "订阅不能按同文匹配确认本端请求")
        XCTAssertNil(model.turns.first?.serverID)
        XCTAssertTrue(model.isSending)
        model.deactivate()
        await send.value
        XCTAssertFalse(model.isSending)
        XCTAssertEqual(model.conversation?.turns.first?.status, .completed)
        XCTAssertEqual(model.turns.last?.idempotencyKey, key, "POST 未确认时仍可用原键查证结果")
    }

    func testRemoteRetryEmptyDeltaSurvivesGETAndReconnectUntilFreshTerminalSnapshot() async throws {
        let reset = expectation(description: "空 delta 已开始重试")
        let reconnected = expectation(description: "重连仍在等待重试回复")
        let failed = expectation(description: "超窗后的全量失败状态已恢复")
        let driver = try ChatSyncDriver([chatTurnFixture(id: "1", status: "failed")])
        driver.onFetch = { count in
            try chatSyncDetail([chatTurnFixture(id: "1", status: count == 2 ? "pending" : "failed")])
        }
        let first = try [chatSyncReady(100), chatSyncDelta(101, text: "")]
        let second = try [chatSyncReady(101, reset: false)]
        let third = try [chatSyncReady(200)]
        driver.onConnect = { count in driver.emit(count == 1 ? first : count == 2 ? second : third) }
        let sync = driver.makeSync()
        let harness = try historyHarness(turns: [chatTurnFixture(id: "1", status: "pending")])
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness), synchronization: sync)
        defer { model.deactivate() }
        let apply = sync.onEvent
        sync.onEvent = { event in apply(event); reset.fulfill() }
        let snapshot = sync.onSnapshot
        sync.onSnapshot = { detail in
            snapshot(detail)
            if driver.fetchCount == 2 { reconnected.fulfill() }
            if driver.fetchCount == 3 { failed.fulfill() }
        }
        sync.start()
        await fulfillment(of: [reset], timeout: 2)
        XCTAssertEqual(model.turns.first?.status, .pending)
        await model.load()
        XCTAssertEqual(model.turns.first?.status, .pending, "GET 的 pending 不能被缓存 failed 盖掉")
        sync.stop()
        sync.start()
        await fulfillment(of: [reconnected], timeout: 2)
        XCTAssertEqual(model.turns.first?.status, .pending)
        XCTAssertEqual(model.turns.first?.reply, "")
        sync.stop()
        sync.start()
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(model.turns.first?.status, .failed, "重试终态丢失时，全量快照仍能结束临时等待态")
    }

    func testSavedRetryEOFDoesNotEraseFailureWithCachedPendingOrFailedState() async throws {
        for status in ["pending", "failed"] {
            let delta = try chatSyncEvent("delta", ["text": #"{"reply":"Partial retry"#])
            let harness = try historyHarness(turns: [chatTurnFixture(id: "1", status: status)], post: delta)
            let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
            await model.load()
            await model.refreshCapabilities()
            await model.retry(id: "1")
            XCTAssertEqual(model.turns.first?.status, .failed)
            XCTAssertEqual(model.turns.first?.reply, "Partial retry")
            XCTAssertNotNil(model.turns.first?.failureMessage, "缓存历史不能擦掉刚发生的网络错误")
            XCTAssertFalse(model.isSending)
            model.deactivate()
            XCTAssertEqual(model.turns.first?.status, .failed)
            XCTAssertNotNil(model.turns.first?.failureMessage)
        }
    }

    func testLeavingDuringSavedRetryKeepsCancellationFailure() async throws {
        let preview = expectation(description: "已保存轮次开始重试预览")
        let delta = try chatSyncEvent("delta", ["text": #"{"reply":"Partial retry"#])
        let harness = try historyHarness(turns: [chatTurnFixture(id: "1", status: "pending")], post: delta, keepsOpen: true)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await model.load()
        await model.refreshCapabilities()
        let observation = chatSyncObserve(model, expectation: preview) { $0.first?.status == .streaming }
        let retry = Task { await model.retry(id: "1") }
        defer { model.deactivate(); retry.cancel() }
        await fulfillment(of: [preview], timeout: 2)
        model.deactivate()
        await retry.value
        withExtendedLifetime(observation) {}
        XCTAssertEqual(model.turns.first?.status, .failed)
        XCTAssertEqual(model.turns.first?.reply, "Partial retry")
        XCTAssertTrue(model.turns.first?.failureMessage?.contains("连接已停止") == true)
    }

    private func historyHarness(turns: [[String: Any]] = [], post: SSEEvent? = nil,
                                keepsOpen: Bool = false) throws -> NetworkTestHarness {
        try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "POST", let post = post {
                return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                        chunks: [Data("event: \(post.event)\ndata: \(post.data)\n\n".utf8)],
                                        keepsConnectionOpen: keepsOpen)
            }
            return try chatJSON(chatDetailFixture(turns: turns))
        }
    }
}

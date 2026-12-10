import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真实聊天消费循环与内存音频句柄，验证自动朗读的启动、停止和文本去重。
/// 每个测试独立保存偏好，不访问设备扬声器，也不读取开发者自己的设置。
@MainActor
final class ChatHistoryAutoReadingTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "ChatHistoryAutoReadingTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testAutomaticPreferenceDefaultsOnAndPersistsIndependentlyOfLanguage() {
        let preferences = ChatReplyPreferences(defaults: defaults)
        XCTAssertTrue(preferences.autoReadReplies, "首次使用聊天时 AI 回复应默认有声")
        preferences.language = .bilingual
        preferences.autoReadReplies = false
        let restored = ChatReplyPreferences(defaults: defaults)
        XCTAssertFalse(restored.autoReadReplies, "显式关闭必须跨实例保存，不能被首次默认值覆盖")
        XCTAssertEqual(restored.language, .bilingual)
        restored.autoReadReplies = true
        XCTAssertTrue(ChatReplyPreferences(defaults: defaults).autoReadReplies)
        XCTAssertEqual(defaults.string(forKey: ChatReplyPreferences.storageKey), "bilingual")
    }

    func testSendCreatesEmptyQueueThenStreamsEachByteOnlyOnceAndKeepsLocalIdentity() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let final = completed(reply: "One. Two. Three. Four. Tail")
        let harness = try network(events: [
            ("delta", ["text": #"{"reply":"One. Tw"#]),
            ("delta", ["text": #"o. Three. Four. Tail","suggestion":"Do not read this"}"#]),
            ("result", chatDetailFixture(turns: [final]))
        ])
        let model = await ready(harness, reading: reading)
        defer { model.deactivate() }
        var beganEmpty = false
        var localID: String?
        let observation = reading.$isReading.sink { active in
            if active {
                beganEmpty = model.turns.last?.reply.isEmpty == true && factory.groups.isEmpty
                localID = model.turns.last?.id
            }
        }
        model.draft = "Hello"
        await model.send()
        withExtendedLifetime(observation) {}
        XCTAssertTrue(beganEmpty, "发送开始即接管空队列，不等第一段文字才创建")
        XCTAssertEqual(model.turns.last?.id, localID)
        XCTAssertEqual(model.turns.last?.serverID, "1")
        XCTAssertEqual(reading.turnID, localID, "正式服务器 ID 到达后，气泡和朗读仍共享稳定的本地 ID")
        XCTAssertEqual(factory.groups.map(\.text), ["One. Two.", "Three. Four."])
        factory.groups[0].done()
        XCTAssertEqual(factory.groups.map(\.text), ["One. Two.", "Three. Four.", "Tail"])
        factory.groups[1].done()
        factory.groups[2].done()
        XCTAssertFalse(reading.isReading)
        XCTAssertTrue(factory.groups.allSatisfy { $0.playCount == 1 && $0.disposeCount == 1 })
    }

    func testResultOnlyReplyFlushesTailForBothLookAheadSettings() async throws {
        for lookAhead in [false, true] {
            let factory = AutoReadingFactory()
            let reading = factory.makeModel()
            await reading.refreshCapability()
            let harness = try network(events: [("result", chatDetailFixture(turns: [completed(reply: "Hi")]))])
            let model = await ready(harness, reading: reading)
            model.readingLookAhead = lookAhead
            model.draft = "Hello"
            await model.send()
            XCTAssertEqual(factory.groups.map(\.text), ["Hi"], "没有 delta 的缓存命中也应自动朗读最终回复")
            XCTAssertEqual(factory.groups.first?.playCount, 1, "final 必须放行前瞻等待中的唯一短尾")
            model.deactivate()
        }
    }

    func testDisabledPreferenceDoesNotAutostartButAllowsManualReading() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let harness = try network(events: [("result", chatDetailFixture(turns: [completed(reply: "Hi")]))])
        let model = await ready(harness, reading: reading)
        defer { model.deactivate() }
        model.replyPreferences.autoReadReplies = false
        model.draft = "Hello"
        await model.send()
        XCTAssertTrue(factory.groups.isEmpty)
        XCTAssertFalse(reading.isReading)
        model.toggleReading(id: try XCTUnwrap(model.turns.last?.id), lookAhead: false)
        XCTAssertEqual(factory.groups.map(\.text), ["Hi"], "自动开关不应禁止用户主动朗读")
    }

    func testManualStopOrDisableThenEnableCannotRestartOnDeltaResetOrResult() async throws {
        for disablesPreference in [false, true] {
            let factory = AutoReadingFactory()
            let reading = factory.makeModel()
            await reading.refreshCapability()
            let harness = try network(events: [
                ("delta", ["text": #"{"reply":"Old"#]),
                ("reset", [:]),
                ("delta", ["text": #"{"reply":"New. Reply. Tail","suggestion":null}"#]),
                ("result", chatDetailFixture(turns: [completed(reply: "New. Reply. Tail")]))
            ])
            let model = await ready(harness, reading: reading)
            var stopped = false
            let observation = model.$turns.sink { rows in
                guard !stopped, rows.last?.reply == "Old" else { return }
                stopped = true
                XCTAssertTrue(reading.isReading)
                if disablesPreference {
                    model.replyPreferences.autoReadReplies = false
                    XCTAssertFalse(reading.isReading, "关闭开关必须同步停止，不等待下一个流事件")
                    model.replyPreferences.autoReadReplies = true
                } else if let id = rows.last?.id {
                    model.toggleReading(id: id, lookAhead: false)
                }
            }
            model.draft = "Hello"
            await model.send()
            withExtendedLifetime(observation) {}
            XCTAssertTrue(stopped)
            XCTAssertTrue(factory.groups.isEmpty, "后续片段、reset、final 都不能恢复已经停止的本轮")
            XCTAssertFalse(reading.isReading)
            XCTAssertEqual(model.turns.last?.reply, "New. Reply. Tail")
            model.deactivate()
        }
    }

    func testResetDisposesOldPreviewAndContinuesOnlyFreshReply() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let harness = try network(events: [
            ("delta", ["text": #"{"reply":"Old. Preview. Tail"#]),
            ("reset", [:]),
            ("delta", ["text": #"{"reply":"New","suggestion":null}"#]),
            ("result", chatDetailFixture(turns: [completed(reply: "New")]))
        ])
        let model = await ready(harness, reading: reading)
        defer { model.deactivate() }
        model.draft = "Hello"
        await model.send()
        XCTAssertEqual(factory.groups.map(\.text), ["Old. Preview.", "New"])
        XCTAssertEqual(factory.groups.first?.disposeCount, 1, "服务端撤销的预览必须释放音频，未成句的旧 Tail 也不能混入新正文")
        XCTAssertEqual(factory.groups.last?.playCount, 1)
        XCTAssertTrue(reading.isReading)
    }

    func testAuthoritativeCorrectionStopsInsteadOfReadingContradictoryText() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let harness = try network(events: [
            ("delta", ["text": #"{"reply":"Old. Preview. Tail","suggestion":null}"#]),
            ("result", chatDetailFixture(turns: [completed(reply: "Corrected reply")]))
        ])
        let model = await ready(harness, reading: reading)
        defer { model.deactivate() }
        model.draft = "Hello"
        await model.send()
        XCTAssertEqual(factory.groups.map(\.text), ["Old. Preview."])
        XCTAssertEqual(factory.groups.first?.disposeCount, 1)
        XCTAssertFalse(reading.isReading)
        XCTAssertEqual(model.turns.last?.reply, "Corrected reply", "界面采用权威正文，但不能继续播放与已读前缀矛盾的内容")
    }

    func testCombiningAccentSplitAcrossDeltaAndFinalDoesNotDuplicateOrLoseBytes() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let harness = try network(events: [
            ("delta", ["text": #"{"reply":"Cafe"#]),
            ("delta", ["text": "\u{301}"]),
            ("result", chatDetailFixture(turns: [completed(reply: "Cafe\u{301}!")]))
        ])
        let model = await ready(harness, reading: reading)
        defer { model.deactivate() }
        model.draft = "Hello"
        await model.send()
        XCTAssertEqual(factory.groups.map(\.text), ["Cafe\u{301}!"], "组合重音只占同一字形的一部分，增量不能按 Character 个数截断")
        XCTAssertEqual(factory.groups.first?.playCount, 1)
    }

    func testFailedOrPendingResultStopsTheWaitingQueue() async throws {
        for status in ["failed", "pending"] {
            let factory = AutoReadingFactory()
            let reading = factory.makeModel()
            await reading.refreshCapability()
            var final = chatTurnFixture(id: "1", status: status)
            final["userText"] = "Hello"
            let harness = try network(events: [("result", chatDetailFixture(turns: [final]))])
            let model = await ready(harness, reading: reading)
            model.draft = "Hello"
            await model.send()
            XCTAssertFalse(reading.isReading, "没有已完成正文的终态不能让空队列永久等待")
            XCTAssertNil(reading.turnID)
            XCTAssertTrue(factory.groups.isEmpty)
            model.deactivate()
        }
    }

    func testExplicitRetryGetsNewAutomaticQueueAfterFailure() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let failed = chatTurnFixture(id: "1", status: "failed")
        var final = chatTurnFixture(id: "1")
        final["reply"] = "Retry reply"
        let harness = try network(events: [("result", chatDetailFixture(turns: [final]))], history: [failed])
        let model = await ready(harness, reading: reading)
        defer { model.deactivate() }
        XCTAssertTrue(factory.groups.isEmpty, "加载失败的历史本身不能触发自动重试或朗读")
        await model.retry(id: "1")
        XCTAssertEqual(factory.groups.map(\.text), ["Retry reply"])
        XCTAssertEqual(reading.turnID, "1")
        XCTAssertEqual(model.turns.last?.status, .done)
    }

    func testNextSendDisposesPreviousAudioAndStartsItsOwnReply() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        var sends = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            sends += 1
            var turn = chatTurnFixture(id: String(sends))
            turn["userText"] = "Message \(sends)"
            turn["reply"] = "Reply \(sends)"
            let data = try JSONSerialization.data(withJSONObject: chatDetailFixture(turns: [turn]))
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                    chunks: [Data("event: result\ndata: \(String(decoding: data, as: UTF8.self))\n\n".utf8)])
        }
        let model = await ready(harness, reading: reading)
        defer { model.deactivate() }
        model.draft = "Message 1"
        await model.send()
        let first = try XCTUnwrap(factory.groups.first)
        XCTAssertEqual(first.disposeCount, 0)
        model.draft = "Message 2"
        await model.send()
        XCTAssertEqual(factory.groups.map(\.text), ["Reply 1", "Reply 2"])
        XCTAssertEqual(first.disposeCount, 1, "新发送必须释放上一轮正在播放的句柄")
        XCTAssertEqual(factory.groups.last?.playCount, 1)
        XCTAssertTrue(reading.isReading)
        XCTAssertEqual(reading.turnID, model.turns.last?.id)
    }

    func testHistoryAndRemoteSynchronizationNeverAutostartEvenWhenReadingIsAvailable() async throws {
        let factory = AutoReadingFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let driver = try ChatSyncDriver([chatTurnFixture(id: "old")])
        let events = try [chatSyncReady(10), chatSyncTurn(11, status: "pending"),
                          chatSyncDelta(12, text: "Remote reply"), chatSyncTurn(13)]
        driver.onConnect = { _ in driver.emit(events) }
        let sync = driver.makeSync()
        let finished = expectation(description: "远端事件全部消费完成")
        let harness = try network(events: [], history: [chatTurnFixture(id: "old")])
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     reading: reading, synchronization: sync,
                                     replyPreferences: ChatReplyPreferences(defaults: defaults))
        defer { model.deactivate() }
        await model.load()
        XCTAssertTrue(factory.groups.isEmpty)
        let apply = sync.onEvent
        sync.onEvent = { event in
            apply(event)
            if event.sequence == 13 { finished.fulfill() }
        }
        sync.start()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertTrue(factory.groups.isEmpty)
        XCTAssertFalse(reading.isReading)
    }

    private func ready(_ harness: NetworkTestHarness, reading: ChatReadingModel) async -> ChatHistoryModel {
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     reading: reading, replyPreferences: ChatReplyPreferences(defaults: defaults))
        await model.load()
        await model.refreshCapabilities()
        return model
    }

    private func completed(reply: String) -> [String: Any] {
        var turn = chatTurnFixture(id: "1")
        turn["userText"] = "Hello"
        turn["reply"] = reply
        return turn
    }

    /// 使用真实 SSE 编码，避免绕开 ChatStreamPreview 的内层 JSON 与 UTF-8 增量解析。
    private func network(events: [(String, [String: Any])], history: [[String: Any]] = []) throws -> NetworkTestHarness {
        let chunks = try events.map { name, payload -> Data in
            let data = try JSONSerialization.data(withJSONObject: payload)
            return Data("event: \(name)\ndata: \(String(decoding: data, as: UTF8.self))\n\n".utf8)
        }
        return try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture(turns: history)) }
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: chunks)
        }
    }
}

/// 句柄只记录行为，完成时机完全由测试控制；因此能够看出是否重复合成或错误释放。
@MainActor
private final class AutoReadingFactory {
    var groups: [AutoReadingGroup] = []

    func makeModel() -> ChatReadingModel {
        ChatReadingModel(status: { true }) { [self] text, _, done, _ in
            let group = AutoReadingGroup(text: text, done: done)
            groups.append(group)
            return group
        }
    }
}

@MainActor
private final class AutoReadingGroup: TTSPlaybackGroup {
    let text: String
    let done: () -> Void
    private(set) var playCount = 0
    private(set) var disposeCount = 0

    init(text: String, done: @escaping () -> Void) {
        self.text = text
        self.done = done
    }

    func play() { playCount += 1 }
    func dispose() { disposeCount += 1 }
}

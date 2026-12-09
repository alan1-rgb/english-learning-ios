import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真实 POST SSE 消费流程验证开关语义，合成句柄只记录动作，不访问 TTS 或真实扬声器。
@MainActor
final class ChatAutoPlayTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "ChatAutoPlayTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testAutoPlayDefaultsOffAndPersistsSeparatelyFromLanguage() {
        let preferences = ChatReplyPreferences(defaults: defaults)
        XCTAssertFalse(preferences.autoPlay)
        preferences.language = .bilingual
        preferences.autoPlay = true
        let restored = ChatReplyPreferences(defaults: defaults)
        XCTAssertTrue(restored.autoPlay)
        XCTAssertEqual(restored.language, .bilingual)
        restored.autoPlay = false
        XCTAssertFalse(ChatReplyPreferences(defaults: defaults).autoPlay)
    }

    func testOpeningHistoryAndRemoteEventsStaySilentButManualReadingWorks() async throws {
        let preferences = ChatReplyPreferences(defaults: defaults)
        preferences.autoPlay = true
        let probe = AutoPlayProbe()
        let history = chatTurnFixture(id: "1")
        let harness = try makeHarness(history: [history])
        let model = makeModel(harness, preferences: preferences, probe: probe)
        defer { model.deactivate() }
        await model.load()
        await model.reading.refreshCapability()
        // 模拟页面初始化及前瞻设置刷新；都不能把历史当成新回复朗读。
        model.setAutoPlay(true, lookAhead: true)
        await model.load()
        let pending = try JSONDecoder().decode(ChatTurn.self, from: JSONSerialization.data(
            withJSONObject: chatTurnFixture(id: "2", status: "pending")))
        // 同步器始终提供默认空闭包，模型初始化后已替换为正式处理函数，直接调用即可。
        model.synchronization.onEvent(.turn(seq: 1, value: pending))
        model.synchronization.onEvent(.delta(seq: 2, turnID: "2", text: "Remote. Reply."))
        let completed = try JSONDecoder().decode(ChatTurn.self, from: JSONSerialization.data(
            withJSONObject: chatTurnFixture(id: "2")))
        model.synchronization.onEvent(.turn(seq: 3, value: completed))
        XCTAssertTrue(probe.groups.isEmpty, "远端预览与完成态都不能自动朗读")
        model.setAutoPlay(false, lookAhead: false)
        model.toggleReading(id: "1", lookAhead: false)
        XCTAssertEqual(probe.groups.map(\.text), ["How do you make it?"])
        XCTAssertEqual(probe.groups.first?.plays, 1, "关闭自动播放不影响手动朗读历史")
    }

    func testDefaultOffDoesNotReadNewReply() async throws {
        let probe = AutoPlayProbe()
        let harness = try makeHarness(events: [("result", finalDetail("Hello."))])
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        defer { model.deactivate() }
        await ready(model)
        await model.send()
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertTrue(probe.groups.isEmpty)
    }

    func testEnablingDuringExistingStreamOnlyAffectsNextSend() async throws {
        let probe = AutoPlayProbe()
        let harness = try makeHarness(events: [
            ("delta", ["text": #"{"reply":"One. Two. Three"#]),
            ("delta", ["text": #". Four. Tail"}"#]),
            ("result", finalDetail("One. Two. Three. Four. Tail"))
        ])
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        defer { model.deactivate() }
        await ready(model)
        // 模拟用户在回复已开始后打开顶栏开关，不能回头朗读已有预览或最终全文。
        let observation = model.$turns.sink { [weak model] turns in
            if turns.last?.status == .streaming { model?.setAutoPlay(true, lookAhead: false) }
        }
        defer { observation.cancel() }
        await model.send()
        XCTAssertTrue(model.replyPreferences.autoPlay)
        XCTAssertTrue(probe.groups.isEmpty)
    }

    func testExplicitRetryCanReadNewGenerationAfterFailedSend() async throws {
        let probe = AutoPlayProbe()
        let success = try wire([("result", finalDetail("Retry reply."))])
        var posts = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            posts += 1
            return posts == 1 ? MockHTTPResponse(statusCode: 503) : success
        }
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        defer { model.deactivate() }
        await ready(model)
        model.setAutoPlay(true, lookAhead: false)
        await model.send()
        XCTAssertTrue(probe.groups.isEmpty)
        let failed = try XCTUnwrap(model.turns.last)
        XCTAssertEqual(failed.status, .failed)
        await model.retry(id: failed.id)
        XCTAssertEqual(probe.groups.map(\.text), ["Retry reply."])
        XCTAssertEqual(probe.groups.first?.plays, 1)
    }

    func testNewStreamReusesOneQueueAndFinalOnlyAppendsUnseenTail() async throws {
        let probe = AutoPlayProbe()
        let harness = try makeHarness(events: [
            ("delta", ["text": #"{"reply":"One. Two. Three"#]),
            ("delta", ["text": #". Four. Tail"}"#]),
            ("result", finalDetail("One. Two. Three. Four. Tail"))
        ])
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        defer { model.deactivate() }
        await ready(model)
        model.setAutoPlay(true, lookAhead: true)
        await model.send()
        XCTAssertEqual(probe.groups.map(\.text), ["One. Two.", "Three. Four."])
        XCTAssertEqual(probe.groups.map(\.plays), [1, 0])
        probe.groups[0].done()
        XCTAssertEqual(probe.groups.map(\.text), ["One. Two.", "Three. Four.", "Tail"])
        probe.groups[1].done()
        probe.groups[2].done()
        XCTAssertEqual(probe.groups.map(\.plays), [1, 1, 1])
        XCTAssertFalse(model.reading.isReading)
    }

    func testResultWithoutDeltasStillReadsOnceAndReloadDoesNotRepeat() async throws {
        let probe = AutoPlayProbe()
        let harness = try makeHarness(events: [("result", finalDetail("A short reply."))])
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        defer { model.deactivate() }
        await ready(model)
        model.setAutoPlay(true, lookAhead: true)
        await model.send()
        XCTAssertEqual(probe.groups.map(\.text), ["A short reply."])
        probe.groups[0].done()
        await model.load()
        XCTAssertEqual(probe.groups.count, 1)
    }

    func testSharedSwitchOffStopsAndLaterDeltasCannotRestartEvenAfterReenable() async throws {
        let preferences = ChatReplyPreferences(defaults: defaults)
        let probe = AutoPlayProbe()
        let harness = try makeHarness(events: [
            ("delta", ["text": #"{"reply":"One. Two. Three"#]),
            ("delta", ["text": #". Four. Tail"}"#]),
            ("result", finalDetail("One. Two. Three. Four. Tail"))
        ])
        let model = makeModel(harness, preferences: preferences, probe: probe)
        let otherModel = makeModel(harness, preferences: preferences, probe: AutoPlayProbe())
        defer { model.deactivate(); otherModel.deactivate() }
        await ready(model)
        model.setAutoPlay(true, lookAhead: false)
        // 在首组创建期间直接从另一个会话关开，覆盖同步通知和后续已缓冲 delta 的竞态。
        probe.onPrepare = {
            otherModel.setAutoPlay(false, lookAhead: false)
            XCTAssertFalse(model.reading.isReading)
            otherModel.setAutoPlay(true, lookAhead: false)
        }
        await model.send()
        XCTAssertEqual(probe.groups.count, 1)
        XCTAssertEqual(probe.groups[0].disposals, 1)
        XCTAssertFalse(model.reading.isReading)
    }

    func testManualStopDuringAutoStreamIsNotOverriddenByLaterDeltas() async throws {
        let probe = AutoPlayProbe()
        let harness = try makeHarness(events: [
            ("delta", ["text": #"{"reply":"One. Two. Three"#]),
            ("delta", ["text": #". Four. Tail"}"#]),
            ("result", finalDetail("One. Two. Three. Four. Tail"))
        ])
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        defer { model.deactivate() }
        await ready(model)
        model.setAutoPlay(true, lookAhead: false)
        probe.onPrepare = { [weak model] in
            guard let model = model, let id = model.reading.turnID else { return }
            model.toggleReading(id: id, lookAhead: false)
        }
        await model.send()
        XCTAssertEqual(probe.groups.count, 1)
        XCTAssertFalse(model.reading.isReading)
        XCTAssertEqual(model.turns.last?.status, .done)
    }

    func testResetStopsAlreadyReadPreviewWithoutRepeatingRewrittenReply() async throws {
        let probe = AutoPlayProbe()
        let harness = try makeHarness(events: [
            ("delta", ["text": #"{"reply":"One. Two. Three"#]), ("reset", [:]),
            ("delta", ["text": #"{"reply":"New. Reply. Tail"}"#]),
            ("result", finalDetail("New. Reply. Tail"))
        ])
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        defer { model.deactivate() }
        await ready(model)
        model.setAutoPlay(true, lookAhead: false)
        await model.send()
        XCTAssertEqual(probe.groups.map(\.text), ["One. Two."])
        XCTAssertEqual(probe.groups[0].disposals, 1)
        XCTAssertFalse(model.reading.isReading)
    }

    func testLeavingWhileStreamingStopsGroupsAndLateCallbacksCannotRestart() async throws {
        let prepared = expectation(description: "首组自动朗读已创建")
        let probe = AutoPlayProbe()
        let response = try wire([("delta", ["text": #"{"reply":"One. Two. Three"#])], keepsOpen: true)
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            return response
        }
        let model = makeModel(harness, preferences: ChatReplyPreferences(defaults: defaults), probe: probe)
        await ready(model)
        model.setAutoPlay(true, lookAhead: false)
        probe.onPrepare = { prepared.fulfill() }
        let sending = Task { await model.send() }
        await fulfillment(of: [prepared], timeout: 2)
        model.deactivate()
        await sending.value
        probe.groups.forEach { $0.done(); $0.failed() }
        XCTAssertFalse(model.reading.isReading)
        XCTAssertEqual(probe.groups.count, 1)
        XCTAssertEqual(probe.groups[0].disposals, 1)
    }

    private func makeModel(_ harness: NetworkTestHarness, preferences: ChatReplyPreferences,
                           probe: AutoPlayProbe) -> ChatHistoryModel {
        ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                         reading: probe.makeReading(), replyPreferences: preferences)
    }

    private func ready(_ model: ChatHistoryModel) async {
        await model.load()
        await model.refreshCapabilities()
        await model.reading.refreshCapability()
        model.draft = "I like coffee."
    }

    private func finalDetail(_ reply: String) -> [String: Any] {
        var turn = chatTurnFixture(id: "1")
        turn["reply"] = reply
        return chatDetailFixture(turns: [turn])
    }

    private func makeHarness(history: [[String: Any]] = [], events: [(String, [String: Any])] = []) throws -> NetworkTestHarness {
        let response = try wire(events)
        return try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture(turns: history)) }
            return response
        }
    }

    private func wire(_ events: [(String, [String: Any])], keepsOpen: Bool = false) throws -> MockHTTPResponse {
        let chunks = try events.map { name, object -> Data in
            let json = try JSONSerialization.data(withJSONObject: object)
            return Data("event: \(name)\ndata: \(String(decoding: json, as: UTF8.self))\n\n".utf8)
        }
        return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: chunks,
                                keepsConnectionOpen: keepsOpen)
    }
}

/// 假句柄保留完成/失败回调，便于验证离页后迟到的底层通知不会恢复播放。
@MainActor
private final class AutoPlayProbe {
    var groups: [AutoPlayGroup] = []
    var onPrepare: (() -> Void)?

    func makeReading() -> ChatReadingModel {
        ChatReadingModel(status: { true }) { [self] text, _, done, failed in
            let group = AutoPlayGroup(text: text, done: done, failed: failed)
            groups.append(group)
            onPrepare?()
            return group
        }
    }
}

@MainActor
private final class AutoPlayGroup: TTSPlaybackGroup {
    let text: String
    let done: () -> Void
    let failed: () -> Void
    var plays = 0
    var disposals = 0

    init(text: String, done: @escaping () -> Void, failed: @escaping () -> Void) {
        self.text = text
        self.done = done
        self.failed = failed
    }

    func play() { plays += 1 }
    func dispose() { disposals += 1 }
}

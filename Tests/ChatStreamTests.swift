import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 外层 SSE 协议和内层 JSON 预览分别验证，所有分块都来自内存，不请求 AI 服务。
final class ChatStreamEventTests: XCTestCase {
    func testDeltaRejectsUnknownKeysAndMalformedPayloads() throws {
        if case .delta(let text) = try ChatStreamEvent.parse(SSEEvent(event: "delta", data: #"{"text":"hello"}"#)) {
            XCTAssertEqual(text, "hello")
        } else { XCTFail("应解析 delta") }
        for event in [SSEEvent(event: "delta", data: #"{"text":null}"#),
                      SSEEvent(event: "delta", data: #"{"text":"a","extra":1}"#),
                      SSEEvent(event: "delta", data: "[]"),
                      SSEEvent(event: "reset", data: #"{"text":""}"#),
                      SSEEvent(event: "done", data: "{}"),
                      SSEEvent(event: "error", data: #"{"code":401,"message":"bad"}"#),
                      SSEEvent(event: "result", data: "{}"),
                      SSEEvent(event: "delta", data: "{")] {
            XCTAssertThrowsError(try ChatStreamEvent.parse(event))
        }
        if case .reset = try ChatStreamEvent.parse(SSEEvent(event: "reset", data: "{}")) {} else {
            XCTFail("空对象应解析为 reset")
        }
    }

    func testBusinessErrorsMapToHTTPStatus() throws {
        let statuses = ["UNAUTHENTICATED": 401, "INVALID_REQUEST": 400, "INVALID_CONVERSATION_TEXT": 400,
                        "CONVERSATION_NOT_FOUND": 404, "CONVERSATION_CONFLICT": 409, "FORBIDDEN": 403,
                        "AI_NOT_CONFIGURED": 503, "INTERNAL_ERROR": 502, "UNKNOWN": 502]
        for (code, expected) in statuses {
            let data = try JSONSerialization.data(withJSONObject: ["code": code, "message": "错误说明"])
            let event = SSEEvent(event: "error", data: String(decoding: data, as: UTF8.self))
            guard case .failure(.http(let status, let actualCode, let message)) = try ChatStreamEvent.parse(event) else {
                return XCTFail("业务错误必须保留状态、code 和 message")
            }
            XCTAssertEqual(status, expected)
            XCTAssertEqual(actualCode, code)
            XCTAssertEqual(message, "错误说明")
        }
    }

    func testPreviewAllScalarBoundariesEscapesAndSuggestionFirst() throws {
        let raw = #"{"suggestion":"不要预览 reply: \"假的回复\"","reply":"Hello, \"friend\"!\n你好 😀 café."}"#
        let scalars = Array(raw.unicodeScalars)
        for boundary in 0...scalars.count {
            var parser = ChatStreamPreview()
            let prefix = String(String.UnicodeScalarView(scalars.prefix(boundary)))
            let suffix = String(String.UnicodeScalarView(scalars.dropFirst(boundary)))
            let partial = try parser.append(prefix)
            XCTAssertFalse(partial.contains("不要预览"))
            XCTAssertEqual(try parser.append(suffix), "Hello, \"friend\"!\n你好 😀 café.")
        }
        var parser = ChatStreamPreview()
        for scalar in raw.unicodeScalars { _ = try parser.append(String(scalar)) }
        XCTAssertEqual(parser.reply, "Hello, \"friend\"!\n你好 😀 café.")
    }

    func testPreviewUnicodeEscapeSurrogatePairsAndCombiningMarks() throws {
        let raw = #"{"reply":"café 😀!","suggestion":null}"#
        var parser = ChatStreamPreview()
        for character in raw { _ = try parser.append(String(character)) }
        XCTAssertEqual(parser.reply, "cafe\u{301} 😀!")
        var split = ChatStreamPreview()
        XCTAssertEqual(try split.append(#"{"reply":"Hi \uD83D"#), "Hi ")
        XCTAssertEqual(try split.append(#"\uDE00!","suggestion":null}"#), "Hi 😀!")
    }

    func testPreviewProgressAndResetNeedsNewParser() throws {
        var parser = ChatStreamPreview()
        XCTAssertEqual(try parser.append(#"{"rep"#), "")
        XCTAssertEqual(try parser.append(#"ly":"Hello"#), "Hello")
        XCTAssertEqual(try parser.append(#" world.","suggestion":null}"#), "Hello world.")
        parser = ChatStreamPreview()
        XCTAssertEqual(try parser.append(#"{"reply":"New.","suggestion":null}"#), "New.")
        for raw in [#"{"reply":"bad\q"}"#, #"{"reply":"a","reply":"b"}"#,
                    #"{"reply":"\uDC00"}"#, #"{"reply":42}"#] {
            var invalid = ChatStreamPreview()
            XCTAssertThrowsError(try invalid.append(raw))
        }
    }
}

@MainActor
final class ChatStreamingModelTests: XCTestCase {
    func testSendRendersOnlyReplyThenUsesAuthoritativeResult() async throws {
        var savedTurn = chatTurnFixture(id: "1")
        savedTurn["userText"] = "  Hello!  "
        savedTurn["reply"] = "Hello there!"
        savedTurn["suggestion"] = "Try a greeting."
        let response = try chatSSE([
            ("delta", ["text": #"{"suggestion":"secret","reply":"Hello"#]),
            ("delta", ["text": #" there!"}"#]),
            ("result", chatDetailFixture(turns: [savedTurn]))
        ])
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/\(chatTestConversationId)/turns/stream")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))))
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(body["text"] as? String, "  Hello!  ", "原始空格也参与幂等校验，不能 trim 后发送")
            XCTAssertEqual(body["replyLanguage"] as? String, "english")
            XCTAssertEqual(body["imageIds"] as? [String], [])
            XCTAssertNil(body["reply_language"])
            return response
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        model.draft = "  Hello!  "
        var snapshots: [[ChatTurnState]] = []
        let observation = model.$turns.sink { snapshots.append($0) }
        await model.send()
        withExtendedLifetime(observation) {}
        XCTAssertTrue(snapshots.contains { $0.last?.status == .pending })
        XCTAssertTrue(snapshots.contains { $0.last?.status == .streaming && $0.last?.reply == "Hello" })
        XCTAssertFalse(snapshots.contains { $0.last?.reply.contains("secret") == true })
        XCTAssertEqual(model.turns.count, 1)
        XCTAssertEqual(model.turns.first?.status, .done)
        XCTAssertEqual(model.turns.first?.reply, "Hello there!")
        XCTAssertEqual(model.turns.first?.suggestions.language, "Try a greeting.")
        XCTAssertFalse(try XCTUnwrap(model.turns.first).showsSuggestions)
        XCTAssertTrue(model.draft.isEmpty)
        XCTAssertFalse(model.isSending)
    }

    func testEOFWithoutResultFailsAndRetryKeepsOriginalKeyAndBodyDespiteEditedDraft() async throws {
        var posts: [(String?, Data)] = []
        var savedTurn = chatTurnFixture(id: "1")
        savedTurn["userText"] = "First input"
        let success = try chatSSE([("result", chatDetailFixture(turns: [savedTurn]))])
        let partial = try chatSSE([("delta", ["text": #"{"reply":"partial"#])])
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            posts.append((request.value(forHTTPHeaderField: "Idempotency-Key"), try requestBodyData(request)))
            return posts.count == 1 ? partial : success
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        // 订阅跨过首次发送和重试两笔请求。重试复用本地轮次，不应让同一个气泡再次入场。
        var insertionIDs: [String] = []
        let observation = model.userBubbleInsertions.sink { insertionIDs.append($0) }
        model.draft = "First input"
        await model.send()
        XCTAssertEqual(model.turns.last?.status, .failed)
        XCTAssertEqual(model.turns.last?.reply, "partial")
        XCTAssertEqual(model.draft, "First input")
        XCTAssertFalse(model.canSend)
        let id = try XCTUnwrap(model.turns.last?.id)
        XCTAssertEqual(insertionIDs, [id], "新发只通知一次，身份是本地轮次而非服务器回执")
        model.draft = "Next draft"
        await model.retry(id: id)
        withExtendedLifetime(observation) {}
        XCTAssertEqual(insertionIDs, [id], "重试不能追加新的入场信号")
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[0].0, posts[1].0)
        let first = try JSONSerialization.jsonObject(with: posts[0].1) as? NSDictionary
        let second = try JSONSerialization.jsonObject(with: posts[1].1) as? NSDictionary
        XCTAssertEqual(first, second)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertEqual(model.draft, "Next draft", "完成旧消息不能清空用户后来输入的新草稿")
    }

    func testSavedFailedTurnRetriesWithoutBodyOrNewIdempotencyKey() async throws {
        let initial = chatDetailFixture(turns: [chatTurnFixture(id: "42", status: "failed")])
        let response = try chatSSE([("result", chatDetailFixture(turns: [chatTurnFixture(id: "42")]))])
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(initial) }
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/\(chatTestConversationId)/turns/42/retry/stream")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Content-Type"))
            return response
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        await model.retry(id: "42")
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertEqual(model.turns.count, 1)
    }

    func testFailedResultReleasesSendKeyAndNextRetryUsesSavedTurn() async throws {
        var posts: [String] = []
        var failed = chatTurnFixture(id: "7", status: "failed")
        failed["userText"] = "Hello"
        var done = chatTurnFixture(id: "7")
        done["userText"] = "Hello"
        let first = try chatSSE([("result", chatDetailFixture(turns: [failed]))])
        let second = try chatSSE([("result", chatDetailFixture(turns: [done]))])
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            posts.append(request.url?.path ?? "")
            if posts.count == 2 { XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key")) }
            return posts.count == 1 ? first : second
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        model.draft = "Hello"
        await model.send()
        let id = try XCTUnwrap(model.turns.last?.id)
        XCTAssertEqual(model.turns.last?.status, .failed)
        XCTAssertEqual(model.turns.last?.serverID, "7")
        XCTAssertNil(model.turns.last?.idempotencyKey)
        XCTAssertEqual(model.draft, "Hello")
        await model.retry(id: id)
        XCTAssertEqual(model.turns.last?.id, id, "正式 ID 到达后仍复用原气泡身份")
        XCTAssertTrue(posts.last?.hasSuffix("/turns/7/retry/stream") == true)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertTrue(model.draft.isEmpty)
    }

    func testResultEndsOpenConnectionWithoutWaitingForEOF() async throws {
        let stopped = expectation(description: "正式结果后释放长连接")
        var turn = chatTurnFixture(id: "1")
        turn["userText"] = "Hello"
        var response = try chatSSE([("result", chatDetailFixture(turns: [turn]))])
        response.keepsConnectionOpen = true
        response.onStop = { stopped.fulfill() }
        let harness = try standardHarness(response: response)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        model.draft = "Hello"
        await model.send()
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertFalse(model.isSending)
    }

    func testStreamingReadingOnlyAppendsUnseenTailAndNewTurnDisposesGroups() async throws {
        var turn = chatTurnFixture(id: "1")
        turn["userText"] = "Hello"
        turn["reply"] = "One. Two. Three. Four. Tail"
        let response = try chatSSE([
            ("delta", ["text": #"{"reply":"One. Two. Three"#]),
            ("delta", ["text": #". Four. Tail","suggestion":null}"#]),
            ("result", chatDetailFixture(turns: [turn]))
        ])
        var next = chatTurnFixture(id: "2")
        next["userText"] = "Next"
        let nextResponse = try chatSSE([("result", chatDetailFixture(turns: [turn, next]))])
        var sends = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            sends += 1
            return sends == 1 ? response : nextResponse
        }
        var groups: [ChatIntegrationGroup] = []
        let reading = ChatReadingModel(status: { true }) { text, _, _, _ in
            let group = ChatIntegrationGroup(text: text)
            groups.append(group)
            return group
        }
        // 本测试专门验证手动起读；独立关闭自动朗读，避免新默认值改变原有的断言目的。
        let suite = "ChatStreamManualReading-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ChatReplyPreferences(defaults: defaults)
        preferences.autoReadReplies = false
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     reading: reading, replyPreferences: preferences)
        await prepare(model)
        await reading.refreshCapability()
        model.draft = "Hello"
        var started = false
        let observation = model.$turns.sink { rows in
            // 在已发布的第一份 streaming 快照起读，之后的片段由真实模型继续追加。
            if !started, let row = rows.last, row.status == .streaming {
                started = true
                reading.start(turnID: row.id, text: row.reply, final: false, lookAhead: false)
            }
        }
        await model.send()
        withExtendedLifetime(observation) {}
        XCTAssertEqual(groups.map(\.text), ["One. Two.", "Three. Four."], "最终全文不得再次追加，预合成也不能超过下一组")
        XCTAssertTrue(reading.isReading)
        model.draft = "Next"
        await model.send()
        XCTAssertTrue(groups.allSatisfy(\.disposed), "新回合必须释放上一轮当前组和预合成组")
        XCTAssertFalse(reading.isReading)
    }

    func testPendingResultStaysPendingAndGETRestoresFinalState() async throws {
        var completed = false
        let pending = chatDetailFixture(turns: [chatTurnFixture(id: "1", status: "pending")])
        let response = try chatSSE([("result", pending)])
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "POST" { return response }
            return try chatJSON(completed ? chatDetailFixture(turns: [chatTurnFixture(id: "1")]) : pending)
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        model.draft = "Next"
        XCTAssertFalse(model.canSend)
        await model.retry(id: "1")
        XCTAssertEqual(model.turns.first?.status, .pending, "有效租约的 retry 可能只返回 pending 快照")
        completed = true
        await model.load()
        XCTAssertEqual(model.turns.first?.status, .done)
        XCTAssertTrue(model.canSend)
        XCTAssertEqual(model.draft, "Next")
    }

    func testResetClearsPreviewAndSuggestionsStayCollapsed() async throws {
        var savedTurn = chatTurnFixture(id: "1")
        savedTurn["userText"] = "Hello"
        savedTurn["reply"] = "New"
        let response = try chatSSE([
            ("delta", ["text": #"{"reply":"Old"#]), ("reset", [:]),
            ("delta", ["text": #"{"reply":"New","suggestion":"secret"}"#]),
            ("result", chatDetailFixture(turns: [savedTurn]))
        ])
        let harness = try standardHarness(response: response)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        model.draft = "Hello"
        var replies: [String] = []
        let observation = model.$turns.sink { replies.append($0.last?.reply ?? "") }
        await model.send()
        withExtendedLifetime(observation) {}
        let old = try XCTUnwrap(replies.firstIndex(of: "Old"))
        XCTAssertTrue(replies.dropFirst(old + 1).contains(""))
        XCTAssertEqual(model.turns.last?.reply, "New")
        XCTAssertFalse(try XCTUnwrap(model.turns.last).showsSuggestions)
    }

    func testHTTPBusinessMalformedAndWrongConversationFailuresKeepInput() async throws {
        let responses = try [
            MockHTTPResponse(statusCode: 503),
            chatSSE([("error", ["code": "CONVERSATION_CONFLICT", "message": "上一轮未完成"])]),
            chatSSE([("delta", ["text": "x", "unexpected": true])]),
            chatSSE([("result", chatDetailFixture(id: "other", turns: [chatTurnFixture()]))]),
            chatSSE([("unknown", [:])])
        ]
        for response in responses {
            let harness = try standardHarness(response: response)
            let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
            await prepare(model)
            model.draft = "Hello"
            await model.send()
            XCTAssertEqual(model.turns.last?.status, .failed)
            XCTAssertEqual(model.draft, "Hello")
            XCTAssertNotNil(model.turns.last?.failureMessage)
            XCTAssertFalse(model.isSending)
        }
    }

    func testGETCannotConfirmUnacknowledgedSendByMatchingText() async throws {
        var saved = false
        var server = chatTurnFixture(id: "1")
        server["userText"] = "Hello"
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "POST" { saved = true; return try chatSSE([]) }
            return try chatJSON(chatDetailFixture(turns: saved ? [server] : []))
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        model.draft = "Hello"
        await model.send()
        let key = try XCTUnwrap(model.turns.last?.idempotencyKey)
        await model.load()
        XCTAssertEqual(model.conversation?.turns.count, 1)
        XCTAssertEqual(model.turns.last?.idempotencyKey, key, "GET 没有请求键，不能猜测某个同文轮次就是本次发送")
        XCTAssertTrue(try XCTUnwrap(model.turns.last).hidesUserMessage, "隐藏重复乐观气泡，但保留独立的待确认操作")
        XCTAssertEqual(model.draft, "Hello")
    }

    func testDeactivationCancelsConnectionAndIgnoresLateWork() async throws {
        let received = expectation(description: "预览已展示")
        let stopped = expectation(description: "连接已取消")
        var response = try chatSSE([("delta", ["text": #"{"reply":"Hello"#])])
        response.keepsConnectionOpen = true
        response.onStop = { stopped.fulfill() }
        let harness = try standardHarness(response: response)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await prepare(model)
        model.draft = "Hello"
        let observation = model.$turns.sink { turns in
            if turns.last?.status == .streaming { received.fulfill() }
        }
        let task = Task { await model.send() }
        await fulfillment(of: [received], timeout: 3)
        XCTAssertTrue(model.isSending)
        await model.send()
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, 1)
        model.deactivate()
        await fulfillment(of: [stopped], timeout: 3)
        await task.value
        withExtendedLifetime(observation) {}
        XCTAssertFalse(model.isSending)
        XCTAssertEqual(model.turns.last?.status, .failed)
        XCTAssertEqual(model.draft, "Hello")
    }

    func testUTF16LengthAndServiceAvailabilityGateNewTurns() async throws {
        let harness = try standardHarness(response: chatSSE([]))
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        model.draft = "Hello"
        XCTAssertFalse(model.canSend)
        await prepare(model)
        model.draft = String(repeating: "😀", count: 1_001)
        XCTAssertFalse(model.canSend)
        model.draft = String(repeating: "😀", count: 1_000)
        XCTAssertTrue(model.canSend)
        model.draft = " \n "
        XCTAssertFalse(model.canSend)
    }

    func testSuggestionsUseSingleSourceAndExpansionSurvivesRefresh() async throws {
        var turn = chatTurnFixture(id: "1")
        turn["suggestion"] = "注意 coffee 重音。coffee：第一音节重读。"
        turn["pronunciationFeedback"] = "注意 coffee 重音。"
        turn["pronunciationIssues"] = [["word": "coffee", "issue": "第一音节重读。", "severity": "medium"]]
        let harness = try NetworkTestHarness { _ in try chatJSON(chatDetailFixture(turns: [turn])) }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await model.load()
        let row = try XCTUnwrap(model.turns.first)
        XCTAssertFalse(row.showsSuggestions)
        XCTAssertEqual(row.userMessage.text, "I like coffee.")
        XCTAssertNotNil(row.suggestions.language)
        XCTAssertNil(row.suggestions.pronunciation)
        XCTAssertTrue(row.suggestions.issues.isEmpty)
        model.toggleSuggestions(id: "1")
        await model.load()
        XCTAssertTrue(try XCTUnwrap(model.turns.first).showsSuggestions)
    }

    private func prepare(_ model: ChatHistoryModel) async {
        await model.load()
        await model.refreshCapabilities()
    }

    private func standardHarness(response: MockHTTPResponse) throws -> NetworkTestHarness {
        try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            return response
        }
    }
}

/// 业务模型集成测试只记录每组合成文字及释放状态，不启动真实音频设备。
@MainActor
private final class ChatIntegrationGroup: TTSPlaybackGroup {
    let text: String
    private(set) var disposed = false
    init(text: String) { self.text = text }
    func play() {}
    func dispose() { disposed = true }
}

/// SSE 在每个 UTF-8 字节处拆块，覆盖原 JSON 转义、中文和事件分隔符跨网络块的情况。
private func chatSSE(_ events: [(String, [String: Any])]) throws -> MockHTTPResponse {
    var wire = ": keep-alive\n\n"
    for (name, payload) in events {
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        wire += "event: \(name)\ndata: \(String(decoding: data, as: UTF8.self))\n\n"
    }
    return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: wire.utf8.map { Data([$0]) })
}

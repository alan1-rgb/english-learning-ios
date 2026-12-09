import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实 ChatService/APIClient/SSE 和假录音器，验证语音最后确实成为携带附件的聊天回合。
@MainActor
final class ChatVoiceHistoryTests: XCTestCase {
    func testVoiceFailureRetriesOriginalAudioTextAndKeyWithoutRetranscription() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        var transcriptions = 0
        var posts: [(String?, Data)] = []
        var turn = chatTurnFixture(id: "81")
        turn["audioId"] = chatVoiceAudioID
        turn["pronunciationFeedback"] = "注意重音"
        turn["suggestion"] = "注意 coffee 的首音节重音。"
        let result = try voiceSSE(chatDetailFixture(turns: [turn]))
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true {
                return try chatJSON(chatCapabilitiesFixture(transcription: true))
            }
            if request.url?.path.hasSuffix("/transcription") == true {
                transcriptions += 1
                return try chatJSON(chatTranscriptionFixture())
            }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            posts.append((request.value(forHTTPHeaderField: "Idempotency-Key"), try requestBodyData(request)))
            return posts.count == 1 ? MockHTTPResponse(statusCode: 503) : result
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: service)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice)
        await model.load()
        await model.refreshCapabilities()
        model.draft = "I like coffee."
        let failed = expectation(description: "原发送失败后可重试")
        let observation = model.$isSending.dropFirst().sink { sending in if !sending { failed.fulfill() } }
        await voice.beginPress()?.value
        recorder.tick()
        let url = try XCTUnwrap(recorder.lastURL)
        await voice.endPress()?.value
        await fulfillment(of: [failed], timeout: 3)
        observation.cancel()
        XCTAssertEqual(model.turns.last?.status, .failed)
        XCTAssertEqual(model.turns.last?.userMessage.audioId, chatVoiceAudioID)
        XCTAssertEqual(model.turns.last?.userMessage.text, "I like coffee.")
        XCTAssertFalse(model.turns.last?.userMessage.text.contains("重音") == true)
        XCTAssertEqual(try Data(contentsOf: url), recorder.bytes)
        let id = try XCTUnwrap(model.turns.last?.id)
        await model.retry(id: id)
        XCTAssertEqual(transcriptions, 1, "回合失败不能重新上传造成新的 audioId")
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[0].0, posts[1].0)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: posts[0].1) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: posts[1].1) as? NSDictionary)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: posts[1].1) as? [String: Any])
        XCTAssertEqual(body["audioId"] as? String, chatVoiceAudioID)
        XCTAssertEqual(body["text"] as? String, "I like coffee.")
        XCTAssertEqual(body["replyLanguage"] as? String, "english")
        XCTAssertEqual(body["imageIds"] as? [String], [])
        XCTAssertNil(body["pronunciationFeedback"])
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertEqual(model.turns.last?.id, id)
        XCTAssertEqual(model.draft, "I like coffee.", "语音回合不清空碰巧同文的键盘草稿")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(model.turns.last?.suggestions.pronunciation, "最终建议存在时不重复附加点评")
    }

    func testTextTranscriptionAppendsDraftWithoutCreatingTurn() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(transcription: true)) }
            if request.url?.path.hasSuffix("/transcription") == true {
                XCTAssertEqual(request.url?.query, "mode=text")
                return try chatJSON(chatTranscriptionFixture())
            }
            XCTAssertEqual(request.httpMethod, "GET", "转文字不应提交回合")
            return try chatJSON(chatDetailFixture())
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: service)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice)
        await model.load()
        await model.refreshCapabilities()
        model.draft = "Existing draft"
        voice.usesVoice = true
        await voice.beginPress()?.value
        recorder.tick()
        voice.move(x: 200, y: -50, width: 200)
        await voice.endPress()?.value
        // 转写完成先展示确认气泡，既不发回合，也不覆盖原输入。
        XCTAssertEqual(model.draft, "Existing draft")
        XCTAssertEqual(voice.phase, .confirming)
        voice.editConfirmedText()
        XCTAssertEqual(model.draft, "Existing draft\nI like coffee.")
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertFalse(model.isSending)
        XCTAssertFalse(voice.usesVoice)
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, 1)
    }

    func testAudioResultCannotMatchUnrelatedTextTurnAndGETKeepsOriginalKey() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        var serverSaved = false
        let textTurn = chatTurnFixture(id: "11")
        var audioTurn = chatTurnFixture(id: "12")
        audioTurn["audioId"] = chatVoiceAudioID
        let wrongResult = try voiceSSE(chatDetailFixture(turns: [textTurn]))
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(transcription: true)) }
            if request.url?.path.hasSuffix("/transcription") == true { return try chatJSON(chatTranscriptionFixture()) }
            if request.httpMethod == "POST" { serverSaved = true; return wrongResult }
            return try chatJSON(chatDetailFixture(turns: serverSaved ? [audioTurn] : []))
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: service)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice)
        await model.load()
        await model.refreshCapabilities()
        let finished = expectation(description: "错误结果结束发送")
        let observation = model.$isSending.dropFirst().sink { if !$0 { finished.fulfill() } }
        await voice.beginPress()?.value
        recorder.tick()
        await voice.endPress()?.value
        await fulfillment(of: [finished], timeout: 3)
        observation.cancel()
        XCTAssertEqual(model.turns.last?.status, .failed)
        let key = try XCTUnwrap(model.turns.last?.idempotencyKey)
        await model.load()
        XCTAssertEqual(model.turns.last?.idempotencyKey, key)
        XCTAssertEqual(model.turns.last?.localAudioID, chatVoiceAudioID)
        XCTAssertTrue(try XCTUnwrap(model.turns.last).hidesUserMessage)
        XCTAssertNotNil(model.turns.last?.recording)
    }

    func testSavedFailedAudioUsesRetryEndpointAndKeepsRecordingUntilCompleted() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        var failed = chatTurnFixture(id: "22", status: "failed")
        failed["audioId"] = chatVoiceAudioID
        var done = chatTurnFixture(id: "22")
        done["audioId"] = chatVoiceAudioID
        let failedResponse = try voiceSSE(chatDetailFixture(turns: [failed]))
        let doneResponse = try voiceSSE(chatDetailFixture(turns: [done]))
        var posts = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(transcription: true)) }
            if request.url?.path.hasSuffix("/transcription") == true { return try chatJSON(chatTranscriptionFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            posts += 1
            if posts == 2 {
                XCTAssertTrue(request.url?.path.hasSuffix("/turns/22/retry/stream") == true)
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                XCTAssertNil(request.httpBody)
                XCTAssertNil(request.httpBodyStream)
            }
            return posts == 1 ? failedResponse : doneResponse
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: service)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice)
        await model.load()
        await model.refreshCapabilities()
        let finished = expectation(description: "服务端失败轮次已确认")
        let observation = model.$isSending.dropFirst().sink { if !$0 { finished.fulfill() } }
        await voice.beginPress()?.value
        recorder.tick()
        let url = try XCTUnwrap(recorder.lastURL)
        await voice.endPress()?.value
        await fulfillment(of: [finished], timeout: 3)
        observation.cancel()
        XCTAssertNil(model.turns.last?.idempotencyKey)
        XCTAssertNotNil(model.turns.last?.recording)
        XCTAssertEqual(model.turns.last?.serverID, "22")
        await model.retry(id: try XCTUnwrap(model.turns.last?.id))
        XCTAssertEqual(posts, 2)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testCapabilityGatePreventsRecordingWithoutDisablingText() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(transcription: false)) }
            return try chatJSON(chatDetailFixture())
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: service)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice)
        XCTAssertFalse(voice.canRecord)
        await model.load()
        await model.refreshCapabilities()
        model.draft = "Hello"
        XCTAssertTrue(model.canSend)
        XCTAssertFalse(model.canRecordVoice)
        XCTAssertNil(voice.beginPress())
        XCTAssertEqual(recorder.starts, 0)
    }
}

private func voiceSSE(_ detail: [String: Any]) throws -> MockHTTPResponse {
    let data = try JSONSerialization.data(withJSONObject: detail)
    let wire = "event: result\ndata: \(String(decoding: data, as: UTF8.self))\n\n"
    return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(wire.utf8)])
}

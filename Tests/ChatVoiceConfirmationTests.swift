import Combine
import XCTest
@testable import EnglishLearning

/// 使用可控转写回调验证新确认流程，测试不申请麦克风、不访问真实后端。
@MainActor
final class ChatVoiceConfirmationTests: XCTestCase {
    func testConfirmationWaitsForUserAndConfirmsOnlyOnce() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let voice = ChatVoiceInputModel(recorder: recorder, service: ChatVoiceTestService())
        var sent: [String] = []
        voice.onConfirmText = { sent.append($0); return true }
        await voice.beginPress()?.value
        recorder.tick()
        voice.move(x: 200, y: -50, width: 200)
        await voice.endPress()?.value
        let url = try XCTUnwrap(voice.file?.url)
        XCTAssertEqual(voice.phase, .confirming)
        XCTAssertTrue(voice.showsOverlay)
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        voice.confirmText()
        voice.confirmText()
        XCTAssertEqual(sent, ["I like coffee."])
        XCTAssertFalse(voice.showsOverlay)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testCancelWhileTranscribingRejectsLateResultAndRemovesFile() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let gate = ChatVoiceTestGate<ChatTranscription>()
        service.handler = { await gate.wait() }
        let voice = ChatVoiceInputModel(recorder: recorder, service: service)
        voice.onConfirmText = { _ in XCTFail("取消不能发送"); return false }
        await voice.beginPress()?.value
        recorder.tick()
        voice.move(x: 200, y: -50, width: 200)
        let operation = voice.endPress()
        await fulfillment(of: [gate.entered], timeout: 2)
        let url = try XCTUnwrap(voice.file?.url)
        XCTAssertTrue(voice.showsTextConfirmation)
        voice.cancelTextConfirmation()
        gate.resolve(try chatTranscriptionValue())
        await operation?.value
        XCTAssertEqual(voice.phase, .idle)
        XCTAssertFalse(voice.showsOverlay)
        XCTAssertTrue(voice.confirmationText.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testFailedConfirmationKeepsTextAndCanCancel() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let voice = ChatVoiceInputModel(recorder: recorder, service: ChatVoiceTestService())
        voice.onConfirmText = { _ in false }
        await voice.beginPress()?.value
        recorder.tick()
        voice.move(x: 200, y: -50, width: 200)
        await voice.endPress()?.value
        voice.confirmText()
        XCTAssertEqual(voice.phase, .confirming)
        XCTAssertEqual(voice.confirmationText, "I like coffee.")
        XCTAssertNotNil(voice.file)
        XCTAssertNotNil(voice.message)
        voice.cancelTextConfirmation()
        XCTAssertNil(voice.file)
        XCTAssertFalse(voice.showsOverlay)
    }

    func testBackgroundKeepsConfirmationWithoutAutomaticSend() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let voice = ChatVoiceInputModel(recorder: recorder, service: ChatVoiceTestService())
        await voice.beginPress()?.value
        recorder.tick()
        voice.move(x: 200, y: -50, width: 200)
        await voice.endPress()?.value
        voice.suspend()
        XCTAssertEqual(voice.phase, .confirming)
        XCTAssertTrue(voice.showsTextConfirmation)
        XCTAssertEqual(voice.confirmationText, "I like coffee.")
        voice.cancelTextConfirmation()
    }

    func testVoicePlaceholderSurvivesFailureAndRetryUsesSameBubble() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let transcription = ChatVoiceTestService()
        let gate = ChatVoiceTestGate<ChatTranscription>()
        transcription.handler = { await gate.wait() }
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(transcription: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            return MockHTTPResponse(statusCode: 503)
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: transcription)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice)
        defer { model.deactivate() }
        await model.load()
        await model.refreshCapabilities()
        await voice.beginPress()?.value
        recorder.tick()
        let operation = voice.endPress()
        // 松手同步创建占位，即使转写请求尚未返回，也只有一个明确属于本次录音的气泡。
        let id = try XCTUnwrap(model.turns.first?.id)
        XCTAssertEqual(model.turns.count, 1)
        XCTAssertTrue(try XCTUnwrap(model.turns.first).isTranscribing)
        XCTAssertEqual(model.turns.first?.recording?.durationMs, 1_500)
        await fulfillment(of: [gate.entered], timeout: 2)
        gate.resolve(try chatTranscriptionValue(status: "UNAVAILABLE", text: nil))
        await operation?.value
        XCTAssertEqual(voice.phase, .failed)
        XCTAssertEqual(model.turns.first?.id, id)
        XCTAssertTrue(voice.canRetry)
        transcription.handler = nil
        let finished = expectation(description: "转写成功后的回合失败保留原气泡")
        let observation = model.$isSending.dropFirst().sink { if !$0 { finished.fulfill() } }
        await model.retry(id: id)
        await fulfillment(of: [finished], timeout: 3)
        observation.cancel()
        XCTAssertEqual(model.turns.count, 1)
        XCTAssertEqual(model.turns.first?.id, id)
        XCTAssertFalse(try XCTUnwrap(model.turns.first).isTranscribing)
        XCTAssertEqual(model.turns.first?.input, "I like coffee.")
        XCTAssertEqual(model.turns.first?.status, .failed)
        let url = try XCTUnwrap(model.turns.first?.recording?.url)
        model.discardFailedVoice(id: id)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testConfirmedTextCreatesOneTurnWithSelectedLanguageAndPreservesDraft() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let suite = "ChatConfirmation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ChatReplyPreferences(defaults: defaults)
        preferences.language = .bilingual
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(transcription: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            return MockHTTPResponse(statusCode: 503)
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: ChatVoiceTestService())
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice,
                                     replyPreferences: preferences)
        defer { model.deactivate() }
        await model.load()
        await model.refreshCapabilities()
        model.draft = "Keep existing draft"
        await voice.beginPress()?.value
        recorder.tick()
        voice.move(x: 200, y: -50, width: 200)
        await voice.endPress()?.value
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(harness.requests.filter { $0.httpMethod == "POST" }.isEmpty)
        let finished = expectation(description: "确认的文字请求结束")
        let observation = model.$isSending.dropFirst().sink { if !$0 { finished.fulfill() } }
        voice.confirmText()
        voice.confirmText()
        await fulfillment(of: [finished], timeout: 3)
        observation.cancel()
        XCTAssertEqual(model.turns.count, 1)
        XCTAssertEqual(model.turns.first?.replyLanguage, .bilingual)
        XCTAssertNil(model.turns.first?.audioID, "转文字确认发送为文字消息，不附加原音频")
        XCTAssertEqual(model.draft, "Keep existing draft")
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, 1)
    }

    func testDiscardFailedTranscriptionRemovesPlaceholderAndFile() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let transcription = ChatVoiceTestService()
        transcription.handler = { throw APIError.network(URLError(.networkConnectionLost)) }
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(transcription: true)) }
            return try chatJSON(chatDetailFixture())
        }
        let service = chatTestService(harness)
        let voice = ChatVoiceInputModel(recorder: recorder, service: transcription)
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: service, voice: voice)
        await model.load()
        await model.refreshCapabilities()
        await voice.beginPress()?.value
        recorder.tick()
        await voice.endPress()?.value
        let id = try XCTUnwrap(model.turns.first?.id)
        let url = try XCTUnwrap(voice.file?.url)
        model.discardFailedVoice(id: id)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertNil(voice.file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(model.canRecordVoice)
        model.deactivate()
    }
}

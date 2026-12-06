import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class ChatHistoryTests: XCTestCase {
    func testHistoryDecodesPairedTurnsAllStatusesAndDoesNotLimitToContextRounds() async throws {
        var turns = (1...8).map { chatTurnFixture(id: String($0)) }
        turns[1] = chatTurnFixture(id: "2", status: "failed")
        turns[2] = chatTurnFixture(id: "3", status: "pending")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/\(chatTestConversationId)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            return try chatJSON(chatDetailFixture(turns: turns))
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await model.load()
        let detail = try XCTUnwrap(model.conversation)
        XCTAssertEqual(detail.title, "自由对话")
        XCTAssertEqual(detail.turns.map(\.id), (1...8).map(String.init))
        XCTAssertEqual(detail.turns[0].status, .completed)
        XCTAssertEqual(detail.turns[1].status, .failed)
        XCTAssertEqual(detail.turns[2].status, .pending)
        XCTAssertEqual(detail.turns[0].userText, "I like coffee.")
        XCTAssertEqual(detail.turns[0].reply, "How do you make it?")
        XCTAssertNil(detail.turns[1].reply)
        XCTAssertTrue(detail.turns[1].assistantText.contains("失败"))
        XCTAssertTrue(detail.turns[2].assistantText.contains("处理中"))
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 1, "读历史不应查询 AI 能力，也不能调用发送或重试接口")
    }

    func testUserAudioAndTranscriptStaySeparateFromAISuggestions() async throws {
        var turn = chatTurnFixture()
        turn["audioId"] = "audio-1"
        turn["audioUrl"] = "/api/v1/ai/conversations/media/audio-1/content"
        turn["suggestion"] = "You can also say: I enjoy coffee."
        turn["pronunciationFeedback"] = "注意 coffee 的重音。"
        turn["pronunciationIssues"] = [
            ["word": "coffee", "issue": "重音放在第一音节。", "severity": "medium"],
            ["word": "coffee", "issue": "注意元音。", "severity": "low"]
        ]
        let harness = try NetworkTestHarness { _ in try chatJSON(chatDetailFixture(turns: [turn])) }
        let detail = try await chatTestService(harness).conversation(id: chatTestConversationId)
        let decoded = try XCTUnwrap(detail.turns.first)
        XCTAssertEqual(decoded.id, "9007199254740993", "大轮次 ID 必须保留字符串精度")
        XCTAssertEqual(decoded.userMessage.text, "I like coffee.", "发音总结不能拼到用户转写里")
        XCTAssertEqual(decoded.userMessage.audioId, "audio-1")
        XCTAssertEqual(decoded.audioUrl, "/api/v1/ai/conversations/media/audio-1/content")
        XCTAssertEqual(decoded.userMessage.createdAt, decoded.createdAt, "时间使用原轮次时间，不制造 AI 回复时间")
        XCTAssertEqual(decoded.suggestions.language, "You can also say: I enjoy coffee.")
        // 最终 suggestion 是 Web 唯一展示来源；原始字段仍保留在 DTO，不能在 UI 再展示一遍。
        XCTAssertNil(decoded.suggestions.pronunciation)
        XCTAssertTrue(decoded.suggestions.issues.isEmpty)
        XCTAssertEqual(decoded.pronunciationFeedback, "注意 coffee 的重音。")
        XCTAssertEqual(decoded.pronunciationIssues.map(\.word), ["coffee", "coffee"])
        XCTAssertEqual(decoded.pronunciationIssues.map(\.severity), ["medium", "low"])
        XCTAssertFalse(decoded.suggestions.isEmpty)
    }

    func testLegacyMissingNullAndEmptyPronunciationFieldsAreAllSupported() async throws {
        var missing = chatTurnFixture(id: "1")
        missing.removeValue(forKey: "pronunciationFeedback")
        missing.removeValue(forKey: "pronunciationIssues")
        var null = chatTurnFixture(id: "2")
        null["pronunciationIssues"] = NSNull()
        var empty = chatTurnFixture(id: "3")
        empty["pronunciationFeedback"] = " \n "
        empty["suggestion"] = "   "
        let harness = try NetworkTestHarness { _ in try chatJSON(chatDetailFixture(turns: [missing, null, empty])) }
        let detail = try await chatTestService(harness).conversation(id: chatTestConversationId)
        for turn in detail.turns {
            XCTAssertTrue(turn.pronunciationIssues.isEmpty)
            XCTAssertTrue(turn.suggestions.isEmpty, "没有建议是合法历史，不应显示虚构点评")
        }
    }

    func testPronunciationOnlySuggestionsSurviveFailedOrPendingReply() async throws {
        var failed = chatTurnFixture(id: "1", status: "failed")
        failed["pronunciationFeedback"] = "注意句尾语调。"
        var pending = chatTurnFixture(id: "2", status: "pending")
        pending["pronunciationIssues"] = [["word": "like", "issue": "辅音需更清晰。", "severity": "high"]]
        let harness = try NetworkTestHarness { _ in try chatJSON(chatDetailFixture(turns: [failed, pending])) }
        let detail = try await chatTestService(harness).conversation(id: chatTestConversationId)
        XCTAssertNil(detail.turns[0].suggestions.language)
        XCTAssertEqual(detail.turns[0].suggestions.pronunciation, "注意句尾语调。")
        XCTAssertFalse(detail.turns[0].suggestions.isEmpty)
        XCTAssertNil(detail.turns[1].suggestions.pronunciation)
        XCTAssertEqual(detail.turns[1].suggestions.issues.first?.word, "like")
        XCTAssertFalse(detail.turns[1].suggestions.isEmpty)
    }

    func testImageOnlyTurnAndBilingualReplyKeepTheirFields() async throws {
        var turn = chatTurnFixture()
        turn["userText"] = ""
        turn["reply"] = "A cup of coffee.\n一杯咖啡。"
        turn["replyLanguage"] = "bilingual"
        turn["images"] = [["id": "image-1", "url": "/api/v1/ai/conversations/media/image-1/content", "contentType": "image/png"]]
        let harness = try NetworkTestHarness { _ in try chatJSON(chatDetailFixture(turns: [turn])) }
        let detail = try await chatTestService(harness).conversation(id: chatTestConversationId)
        let decoded = try XCTUnwrap(detail.turns.first)
        XCTAssertTrue(decoded.userMessage.text.isEmpty)
        XCTAssertEqual(decoded.userMessage.images.first?.id, "image-1")
        XCTAssertEqual(decoded.userMessage.images.first?.contentType, "image/png")
        XCTAssertEqual(decoded.replyLanguage, "bilingual")
        XCTAssertEqual(decoded.assistantText, "A cup of coffee.\n一杯咖啡。")
        XCTAssertEqual(harness.requests.count, 1, "读取详情不应预先下载音频")
    }

    func testEmptyHistoryIsSuccessAndErrorRetryPreservesExistingDetail() async throws {
        var calls = 0
        let harness = try NetworkTestHarness { _ in
            calls += 1
            if calls == 1 || calls == 3 { return MockHTTPResponse(statusCode: 500) }
            return try chatJSON(chatDetailFixture(turns: calls == 2 ? [] : [chatTurnFixture()]))
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await model.load()
        XCTAssertNil(model.conversation)
        XCTAssertNotNil(model.errorMessage)
        await model.load()
        XCTAssertEqual(model.conversation?.turns.count, 0)
        XCTAssertNil(model.errorMessage)
        await model.load()
        XCTAssertEqual(model.conversation?.turns.count, 0, "刷新失败时保留之前读到的详情")
        XCTAssertNotNil(model.errorMessage)
        await model.load()
        XCTAssertEqual(model.conversation?.turns.count, 1)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testUnknownStatusAndMalformedIssuesProduceRetryableHistoryError() async throws {
        var unknown = chatTurnFixture(status: "unknown")
        unknown["reply"] = NSNull()
        var badIssues = chatTurnFixture()
        badIssues["pronunciationIssues"] = "[]"
        for turn in [unknown, badIssues] {
            let harness = try NetworkTestHarness { _ in try chatJSON(chatDetailFixture(turns: [turn])) }
            let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
            await model.load()
            XCTAssertNil(model.conversation)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertFalse(model.isLoading)
        }
    }

    func testSwitchingAudioCancelsOldDownloadAndLeavingCancelsCurrent() async throws {
        let firstStarted = expectation(description: "第一段音频开始下载")
        let secondStarted = expectation(description: "第二段音频开始下载")
        let firstStopped = expectation(description: "第一段音频下载取消")
        let secondStopped = expectation(description: "第二段音频下载取消")
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/audio-1/content") == true {
                firstStarted.fulfill()
                return MockHTTPResponse(headers: ["Content-Type": "audio/mpeg"], keepsConnectionOpen: true,
                                        onStop: { firstStopped.fulfill() })
            }
            XCTAssertTrue(request.url?.path.hasSuffix("/audio-2/content") == true)
            secondStarted.fulfill()
            return MockHTTPResponse(headers: ["Content-Type": "audio/mpeg"], keepsConnectionOpen: true,
                                    onStop: { secondStopped.fulfill() })
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        model.toggleAudio(id: "audio-1")
        await fulfillment(of: [firstStarted], timeout: 2)
        model.toggleAudio(id: "audio-1")
        XCTAssertEqual(harness.requests.count, 1, "加载中重复点击不会多下载一次")
        model.toggleAudio(id: "audio-2")
        await fulfillment(of: [secondStarted, firstStopped], timeout: 2)
        XCTAssertEqual(model.selectedAudioId, "audio-2")
        XCTAssertTrue(model.isLoadingAudio)
        model.stopAudio()
        await fulfillment(of: [secondStopped], timeout: 2)
        XCTAssertNil(model.selectedAudioId)
        XCTAssertFalse(model.isLoadingAudio)
        XCTAssertFalse(model.audio.isPlaying)
        XCTAssertNil(model.audioErrorMessage)
    }

    func testTimestampSupportsSecondsFractionsOffsetsAndInvalidFallback() throws {
        let whole = try XCTUnwrap(ChatTimestamp.date("2026-12-06T08:00:00Z"))
        let fractional = try XCTUnwrap(ChatTimestamp.date("2026-12-06T08:00:00.123Z"))
        let offset = try XCTUnwrap(ChatTimestamp.date("2026-12-06T16:00:00+08:00"))
        XCTAssertEqual(fractional.timeIntervalSince(whole), 0.123, accuracy: 0.001)
        XCTAssertEqual(whole, offset)
        XCTAssertNil(ChatTimestamp.date("not-a-time"))
        XCTAssertEqual(ChatTimestamp.text("not-a-time"), "not-a-time")
        XCTAssertFalse(ChatTimestamp.text("2026-12-06T08:00:00Z").isEmpty)
    }
}

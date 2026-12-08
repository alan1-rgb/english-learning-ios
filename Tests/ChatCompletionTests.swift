import Combine
import Foundation
import UIKit
import XCTest
@testable import EnglishLearning

/// 使用隔离偏好和 URLProtocol，核对回填、发送、失败重试与新建场景的真实模型链路。
/// 所有网络响应都是内存夹具，不请求部署环境或付费 AI 服务。
@MainActor
final class ChatCompletionTests: XCTestCase {
    private let imageID = "1bd97329-99ed-4c44-bec6-b232f00cb24d"
    private let audioID = "9bd97329-99ed-4c44-bec6-b232f00cb24d"
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() async throws {
        suiteName = "ChatCompletionTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
    }

    func testReplyLanguageDefaultsPersistsAndRejectsUnknownValues() {
        let preference = ChatReplyPreferences(defaults: defaults)
        XCTAssertEqual(preference.language, .english)
        preference.language = .bilingual
        XCTAssertEqual(ChatReplyPreferences(defaults: defaults).language, .bilingual)
        XCTAssertEqual(defaults.string(forKey: ChatReplyPreferences.storageKey), "bilingual")
        preference.language = .english
        XCTAssertEqual(ChatReplyPreferences(defaults: defaults).language, .english)
        for invalid: Any in ["translation", "", 42] {
            defaults.set(invalid, forKey: ChatReplyPreferences.storageKey)
            XCTAssertEqual(ChatReplyPreferences(defaults: defaults).language, .english)
        }
    }

    func testEachNewTurnUsesSelectedLanguageAndRetryKeepsOriginalBody() async throws {
        var posts: [(String?, Data)] = []
        var saved: [[String: Any]] = []
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            let bytes = try requestBodyData(request)
            posts.append((request.value(forHTTPHeaderField: "Idempotency-Key"), bytes))
            // 第一次发送断网，切换偏好后确认原请求必须仍用 bilingual。
            if posts.count == 1 { return MockHTTPResponse(statusCode: 503) }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            var turn = chatTurnFixture(id: String(posts.count))
            turn["userText"] = body["text"]
            turn["replyLanguage"] = body["replyLanguage"]
            saved.append(turn)
            return try self.result(saved)
        }
        let preferences = ChatReplyPreferences(defaults: defaults)
        let model = await ready(harness, preferences: preferences)
        preferences.language = .bilingual
        model.draft = "First"
        await model.send()
        XCTAssertEqual(model.turns.last?.status, .failed)
        let id = try XCTUnwrap(model.turns.last?.id)
        preferences.language = .english
        await model.retry(id: id)
        XCTAssertEqual(model.turns.last?.status, .done, "bilingual 正式结果必须匹配本轮，不能仍写死 english")
        XCTAssertEqual(posts[0].0, posts[1].0)
        // JSON 对象键顺序不属于请求语义；比较字段，而不是依赖编码器恰好输出同一字节顺序。
        XCTAssertEqual(try JSONSerialization.jsonObject(with: posts[0].1) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: posts[1].1) as? NSDictionary)
        model.draft = "Next"
        await model.send()
        XCTAssertEqual(model.turns.last?.status, .done)
        let languages = try posts.map { try XCTUnwrap(JSONSerialization.jsonObject(with: $0.1) as? [String: Any])["replyLanguage"] as? String }
        XCTAssertEqual(languages, ["bilingual", "bilingual", "english"])
        XCTAssertNotEqual(posts[1].0, posts[2].0)
    }

    func testResendDraftKeepsRawFeedbackEvenWhenFinalSuggestionHidesIt() throws {
        let original = try decodeTurn(voiceFixture())
        XCTAssertNil(original.suggestions.pronunciation, "最终建议存在时，历史展示会折叠原点评")
        let restored = try XCTUnwrap(ChatResendDraft(turn: ChatTurnState(turn: original)))
        XCTAssertEqual(restored.text, original.userText)
        XCTAssertEqual(restored.audioID, audioID)
        XCTAssertEqual(restored.images.map(\.id), [imageID])
        XCTAssertEqual(restored.pronunciationFeedback, "请重读 coffee 的首音节。")
        XCTAssertEqual(restored.pronunciationIssues.first?.word, "coffee")
        XCTAssertNil(ChatResendDraft(turn: ChatTurnState(text: "纯文字", key: UUID())))
    }

    func testEditResendCreatesNewTurnWithoutReuploadingAndPreservesHistory() async throws {
        let original = voiceFixture()
        var posts: [[String: Any]] = []
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture(turns: [original])) }
            XCTAssertTrue(request.url?.path.hasSuffix("/turns/stream") == true, "不重新转写、上传或修改历史")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            posts.append(body)
            var next = original
            next["id"] = "43"
            next["userText"] = body["text"]
            next["replyLanguage"] = body["replyLanguage"]
            return try self.result([original, next])
        }
        let preferences = ChatReplyPreferences(defaults: defaults)
        preferences.language = .bilingual
        let model = await ready(harness, preferences: preferences)
        model.voice.usesVoice = true
        XCTAssertTrue(model.prepareResend(id: "42"))
        XCTAssertFalse(model.voice.usesVoice)
        XCTAssertEqual(model.draft, "I ordered coffee")
        XCTAssertEqual(model.resendDraft?.audioID, audioID)
        XCTAssertEqual(model.images.items.first?.reference?.id, imageID)
        XCTAssertTrue(model.images.isReady)
        XCTAssertTrue(posts.isEmpty, "回填和聚焦不应自动发送")
        model.draft = "I ordered a coffee."
        var pending: ChatTurnState?
        let observation = model.$turns.sink { turns in
            if let turn = turns.last, turn.serverID == nil { pending = turn }
        }
        await model.send()
        observation.cancel()
        let body = try XCTUnwrap(posts.first)
        XCTAssertEqual(body["text"] as? String, "I ordered a coffee.")
        XCTAssertEqual(body["audioId"] as? String, audioID)
        XCTAssertEqual(body["imageIds"] as? [String], [imageID])
        XCTAssertEqual(body["replyLanguage"] as? String, "bilingual")
        XCTAssertNil(body["pronunciationFeedback"], "服务器依据原 audioId 读取可信点评，不接收客户端伪造点评")
        XCTAssertEqual(pending?.suggestions.pronunciation, "请重读 coffee 的首音节。")
        XCTAssertEqual(model.turns.count, 2)
        XCTAssertEqual(model.turns.first?.input, "I ordered coffee")
        XCTAssertEqual(model.turns.first?.audioID, audioID)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertEqual(model.turns.last?.serverTurn?.pronunciationFeedback, "请重读 coffee 的首音节。")
        XCTAssertTrue(model.draft.isEmpty)
        XCTAssertNil(model.resendDraft)
    }

    func testFailedResendPreservesAudioFeedbackAndImmutableRetry() async throws {
        let original = voiceFixture()
        var bodies: [Data] = []
        var keys: [String?] = []
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture(turns: [original])) }
            bodies.append(try requestBodyData(request))
            keys.append(request.value(forHTTPHeaderField: "Idempotency-Key"))
            return MockHTTPResponse(statusCode: 503)
        }
        let preferences = ChatReplyPreferences(defaults: defaults)
        let model = await ready(harness, preferences: preferences)
        XCTAssertTrue(model.prepareResend(id: "42"))
        model.draft = "Edited"
        await model.send()
        let failed = try XCTUnwrap(model.turns.last)
        XCTAssertEqual(failed.status, .failed)
        let copiedAgain = try XCTUnwrap(ChatResendDraft(turn: failed))
        XCTAssertEqual(copiedAgain.pronunciationFeedback, "请重读 coffee 的首音节。")
        XCTAssertEqual(copiedAgain.pronunciationIssues.first?.word, "coffee")
        XCTAssertEqual(copiedAgain.images.map(\.id), [imageID])
        model.draft = "Later draft"
        preferences.language = .bilingual
        await model.retry(id: failed.id)
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: bodies[0]) as? NSDictionary,
                       try JSONSerialization.jsonObject(with: bodies[1]) as? NSDictionary)
        XCTAssertEqual(keys[0], keys[1])
        XCTAssertEqual(model.draft, "Later draft")
        XCTAssertEqual(model.resendDraft?.audioID, audioID)
    }

    func testRestoredImagesShareFiveImageLimitAndInvalidRestoreIsAtomic() throws {
        let harness = try NetworkTestHarness { _ in XCTFail("回填不应联网"); return MockHTTPResponse(statusCode: 500) }
        let images = ChatImageInputModel(service: chatTestService(harness))
        let references = (0..<5).map { _ in ChatImage(id: UUID().uuidString.lowercased(), url: "", contentType: "image/jpeg") }
        XCTAssertTrue(images.restoreReferences(references, localData: [:]))
        XCTAssertTrue(images.isReady)
        XCTAssertEqual(images.remainingCount, 0)
        XCTAssertFalse(images.add(ChatImagePayload(data: Data([1]))))
        XCTAssertFalse(images.restoreReferences(references + [references[0]], localData: [:]))
        XCTAssertEqual(images.items.compactMap(\.reference).map(\.id), references.map(\.id))
    }

    func testPastedImageUsesSharedUploadThenSendsImageID() async throws {
        let reference: [String: Any] = ["id": imageID, "url": "/media/image", "contentType": "image/jpeg"]
        var uploadCount = 0
        var sentImages: [String] = []
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            if request.url?.path.hasSuffix("/images") == true {
                uploadCount += 1
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data;") == true)
                return try chatJSON(reference)
            }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            sentImages = try XCTUnwrap(body["imageIds"] as? [String])
            var saved = chatTurnFixture()
            saved["userText"] = ""
            saved["images"] = [reference]
            return try self.result([saved])
        }
        let model = await ready(harness)
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.image = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).image { context in
            UIColor(Tokens.Colors.primary).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let input = ChatComposerTextView.ComposerTextView(pasteboard: board)
        var pasted: [UIImage] = []
        input.onPasteImages = { pasted = $0 }
        input.paste(nil)
        XCTAssertEqual(pasted.count, 1)
        // 与页面回调完全相同的公开导入/上传链路；最终检查 POST 正文的 imageIds。
        let imported = await model.images.importImages(count: pasted.count) { try ChatImagePayload.make(image: pasted[$0]) }
        XCTAssertTrue(imported)
        XCTAssertFalse(model.canSend)
        await model.images.uploadPending()
        XCTAssertTrue(model.canSend)
        await model.send()
        XCTAssertEqual(uploadCount, 1)
        XCTAssertEqual(sentImages, [imageID])
        XCTAssertEqual(model.turns.last?.status, .done)
    }

    func testScenarioSelectionCreatesSeparateConversationAndKeepsOldHistory() async throws {
        let nextID = UUID().uuidString.lowercased()
        var created = false
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.url?.path.hasSuffix("/scenarios") == true { return try chatJSON(chatScenariosFixture()) }
            if request.httpMethod == "POST" {
                XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations")
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String])
                XCTAssertEqual(body, ["scenarioId": "coffee"])
                created = true
                return try chatJSON(chatDetailFixture(id: nextID, scenarioId: "coffee"))
            }
            XCTAssertEqual(request.httpMethod, "GET", "切场景不能 PATCH 或 DELETE 原会话")
            return try chatJSON(created ? [chatSummaryFixture(id: nextID, scenarioId: "coffee"), chatSummaryFixture()] : [chatSummaryFixture()])
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.refreshConversations()
        let oldHistory = model.history(id: chatTestConversationId)
        oldHistory.draft = "原场景草稿"
        await model.prepareCreation()
        model.selectScenario("coffee")
        let detail = await model.createSelectedConversation()
        XCTAssertEqual(detail?.id, nextID)
        await model.refreshConversations()
        XCTAssertEqual(model.conversations.map(\.id), [nextID, chatTestConversationId])
        XCTAssertTrue(model.history(id: chatTestConversationId) === oldHistory)
        XCTAssertEqual(oldHistory.draft, "原场景草稿")
        XCTAssertFalse(model.history(id: nextID) === oldHistory)
    }

    private func ready(_ harness: NetworkTestHarness, preferences: ChatReplyPreferences? = nil) async -> ChatHistoryModel {
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     replyPreferences: preferences ?? ChatReplyPreferences(defaults: defaults))
        await model.load()
        await model.refreshCapabilities()
        return model
    }

    private func voiceFixture() -> [String: Any] {
        var turn = chatTurnFixture(id: "42")
        turn["userText"] = "I ordered coffee"
        turn["audioId"] = audioID
        turn["images"] = [["id": imageID, "url": "/media/image", "contentType": "image/jpeg"]]
        turn["suggestion"] = "最终表达建议"
        turn["pronunciationFeedback"] = "请重读 coffee 的首音节。"
        turn["pronunciationIssues"] = [["word": "coffee", "issue": "重读首音节", "severity": "minor"]]
        return turn
    }

    private func decodeTurn(_ value: [String: Any]) throws -> ChatTurn {
        try JSONDecoder().decode(ChatTurn.self, from: JSONSerialization.data(withJSONObject: value))
    }

    private func result(_ turns: [[String: Any]]) throws -> MockHTTPResponse {
        let json = try JSONSerialization.data(withJSONObject: chatDetailFixture(turns: turns))
        return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                chunks: [Data("event: result\ndata: \(String(decoding: json, as: UTF8.self))\n\n".utf8)])
    }
}

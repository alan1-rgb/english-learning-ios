import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 集成测试经过真实 ChatService / APIClient / SSEClient，只用 URLProtocol 替代网络。
/// 同时核对发送与恢复，防止只给 JSON 增加 imageIds，却在失败重试或历史匹配时丢掉图片。
@MainActor
final class ChatImageHistoryTests: XCTestCase {
    private let imageA = "f53f2a72-4d3e-4128-88fb-f867df9266ef"
    private let imageB = "d9047aa1-1b12-4594-b365-a8aa0541ba43"

    func testImageOnlySendKeepsOrderAndRendersLocalThenAuthoritativeImages() async throws {
        let ids = [imageB, imageA]
        var uploads = 0
        var saved = chatTurnFixture(id: "1")
        saved["userText"] = ""
        saved["images"] = ids.map(imageFixture)
        let response = try result(saved)
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true {
                return try chatJSON(chatCapabilitiesFixture(vision: true))
            }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            if request.url?.path.hasSuffix("/images") == true {
                defer { uploads += 1 }
                return try chatJSON(self.imageFixture(ids[uploads]))
            }
            let body = try self.body(request)
            XCTAssertEqual(body["text"] as? String, "", "纯图片也必须明确传空正文，不能省略 text")
            XCTAssertEqual(body["imageIds"] as? [String], ids, "顺序属于幂等请求，不能排序")
            XCTAssertEqual(body["replyLanguage"] as? String, "english")
            return response
        }
        let model = await ready(harness)
        XCTAssertFalse(model.canSend)
        model.images.add(ChatImagePayload(data: Data([1, 2])))
        model.images.add(ChatImagePayload(data: Data([3, 4])))
        XCTAssertFalse(model.canSend, "上传未完成不能发送")
        await model.images.uploadPending()
        XCTAssertTrue(model.canSend)
        XCTAssertFalse(model.canRecordVoice, "图片草稿不能被自动语音发送顺带接管")
        var snapshots: [ChatTurnState] = []
        let observation = model.$turns.sink { if let turn = $0.last { snapshots.append(turn) } }
        await model.send()
        withExtendedLifetime(observation) {}
        XCTAssertEqual(uploads, 2)
        XCTAssertTrue(model.images.items.isEmpty)
        let local = try XCTUnwrap(snapshots.first(where: { $0.serverID == nil }))
        XCTAssertEqual(local.userMessage.images.map(\.id), ids)
        XCTAssertEqual(local.userMessage.localImageData[ids[0]], Data([1, 2]))
        XCTAssertEqual(local.userMessage.localImageData[ids[1]], Data([3, 4]))
        let final = try XCTUnwrap(model.turns.last)
        XCTAssertEqual(final.status, .done)
        XCTAssertEqual(final.userMessage.images.map(\.id), ids)
        XCTAssertTrue(final.localImageData.isEmpty, "正式完成后释放回合本机 JPEG 备份")
        XCTAssertFalse(model.canSend)
    }

    func testUnacknowledgedRetryKeepsImagesTextAndKeyWithoutUploadingAgain() async throws {
        var uploads = 0
        var posts: [(String?, [String: Any])] = []
        var saved = chatTurnFixture(id: "1")
        saved["userText"] = "  Describe this.  "
        saved["images"] = [imageFixture(imageA)]
        let success = try result(saved)
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            if request.url?.path.hasSuffix("/images") == true {
                uploads += 1
                return try chatJSON(self.imageFixture(self.imageA))
            }
            posts.append((request.value(forHTTPHeaderField: "Idempotency-Key"), try self.body(request)))
            return posts.count == 1 ? MockHTTPResponse(headers: ["Content-Type": "text/event-stream"]) : success
        }
        let model = await ready(harness)
        model.draft = "  Describe this.  "
        model.images.add(ChatImagePayload(data: Data([9])))
        await model.images.uploadPending()
        await model.send()
        let failed = try XCTUnwrap(model.turns.last)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.localImageData[imageA], Data([9]))
        XCTAssertEqual(failed.localImages.map(\.id), [imageA])
        XCTAssertTrue(model.images.items.isEmpty, "失败由气泡负责重试，不能把同一附件重新放回草稿")
        model.draft = "Next draft"
        await model.retry(id: failed.id)
        XCTAssertEqual(uploads, 1)
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts.first?.0, posts.last?.0)
        XCTAssertEqual(posts.first?.1 as NSDictionary?, posts.last?.1 as NSDictionary?)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertEqual(model.draft, "Next draft")
    }

    func testSavedFailedImageTurnUsesRetryEndpointWithoutBody() async throws {
        var failed = chatTurnFixture(id: "41", status: "failed")
        failed["userText"] = ""
        failed["images"] = [imageFixture(imageA)]
        var completed = failed
        completed["status"] = "completed"
        completed["reply"] = "A cup."
        let response = try result(completed)
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture(turns: [failed])) }
            XCTAssertTrue(request.url?.path.hasSuffix("/turns/41/retry/stream") == true)
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            return response
        }
        let model = await ready(harness)
        XCTAssertEqual(model.turns.first?.userMessage.images.map(\.id), [imageA])
        await model.retry(id: "41")
        XCTAssertEqual(model.turns.first?.status, .done)
        XCTAssertEqual(model.turns.first?.userMessage.images.map(\.id), [imageA])
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, 1)
    }

    func testFailedResultRetainsImagesAndSwitchesToServerRetry() async throws {
        var failed = chatTurnFixture(id: "7", status: "failed")
        failed["userText"] = "Photo"
        failed["images"] = [imageFixture(imageA)]
        var done = failed
        done["status"] = "completed"
        done["reply"] = "A photo."
        let first = try result(failed)
        let second = try result(done)
        var sends = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            if request.url?.path.hasSuffix("/images") == true { return try chatJSON(self.imageFixture(self.imageA)) }
            sends += 1
            if sends == 2 {
                XCTAssertTrue(request.url?.path.hasSuffix("/turns/7/retry/stream") == true)
                XCTAssertNil(request.httpBody)
                XCTAssertNil(request.httpBodyStream)
            }
            return sends == 1 ? first : second
        }
        let model = await ready(harness)
        model.draft = "Photo"
        model.images.add(ChatImagePayload(data: Data([1])))
        await model.images.uploadPending()
        await model.send()
        let turn = try XCTUnwrap(model.turns.last)
        XCTAssertNil(turn.idempotencyKey)
        XCTAssertEqual(turn.status, .failed)
        XCTAssertEqual(turn.userMessage.images.map(\.id), [imageA])
        XCTAssertEqual(turn.localImageData[imageA], Data([1]))
        await model.retry(id: turn.id)
        XCTAssertEqual(model.turns.last?.status, .done)
        XCTAssertTrue(model.draft.isEmpty)
    }

    func testGETOnlyHidesMatchingOrderedImagesAndNeverConfirmsSend() async throws {
        for matches in [false, true] {
            var sent = false
            var server = chatTurnFixture(id: "1")
            server["userText"] = "Same text"
            server["images"] = [imageFixture(matches ? imageA : imageB)]
            let harness = try NetworkTestHarness { request in
                if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
                if request.url?.path.hasSuffix("/images") == true { return try chatJSON(self.imageFixture(self.imageA)) }
                if request.httpMethod == "POST" {
                    sent = true
                    return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"])
                }
                return try chatJSON(chatDetailFixture(turns: sent ? [server] : []))
            }
            let model = await ready(harness)
            model.draft = "Same text"
            model.images.add(ChatImagePayload(data: Data([1])))
            await model.images.uploadPending()
            await model.send()
            let key = try XCTUnwrap(model.turns.last?.idempotencyKey)
            await model.load()
            let unresolved = try XCTUnwrap(model.turns.last)
            XCTAssertEqual(unresolved.idempotencyKey, key)
            XCTAssertEqual(unresolved.hidesUserMessage, matches, "同文但不同图片不是重复气泡")
            XCTAssertEqual(unresolved.localImages.map(\.id), [imageA])
        }
    }

    func testResultWithDifferentImageReferenceCannotConfirmOriginalRequest() async throws {
        var wrong = chatTurnFixture(id: "1")
        wrong["userText"] = "Photo"
        wrong["images"] = [imageFixture(imageB)]
        let response = try result(wrong)
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            if request.url?.path.hasSuffix("/images") == true { return try chatJSON(self.imageFixture(self.imageA)) }
            return response
        }
        let model = await ready(harness)
        model.draft = "Photo"
        model.images.add(ChatImagePayload(data: Data([1])))
        await model.images.uploadPending()
        await model.send()
        XCTAssertEqual(model.turns.last?.status, .failed)
        XCTAssertNotNil(model.turns.last?.idempotencyKey)
        XCTAssertEqual(model.turns.last?.userMessage.images.map(\.id), [imageA])
    }

    func testVisionCapabilityLossBlocksImagesButDoesNotDiscardThemOrBlockPlainText() async throws {
        var vision = true
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: vision)) }
            if request.url?.path.hasSuffix("/images") == true { return try chatJSON(self.imageFixture(self.imageA)) }
            return try chatJSON(chatDetailFixture())
        }
        let model = await ready(harness)
        model.draft = "Photo"
        model.images.add(ChatImagePayload(data: Data([1])))
        await model.images.uploadPending()
        XCTAssertTrue(model.canSend)
        vision = false
        await model.refreshCapabilities()
        XCTAssertFalse(model.canSelectImages)
        XCTAssertFalse(model.canSend)
        XCTAssertEqual(model.images.items.first?.reference?.id, imageA)
        model.images.remove(id: try XCTUnwrap(model.images.items.first?.id))
        XCTAssertTrue(model.canSend, "视觉能力不能阻止纯文字发送")
    }

    func testDeactivationCancelsImageTurnButKeepsOriginalReferenceAndBytes() async throws {
        let started = expectation(description: "SSE 已建立")
        let stopped = expectation(description: "SSE 已取消")
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture(vision: true)) }
            if request.httpMethod == "GET" { return try chatJSON(chatDetailFixture()) }
            if request.url?.path.hasSuffix("/images") == true { return try chatJSON(self.imageFixture(self.imageA)) }
            started.fulfill()
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], keepsConnectionOpen: true,
                                    onStop: { stopped.fulfill() })
        }
        let model = await ready(harness)
        model.images.add(ChatImagePayload(data: Data([1, 2])))
        await model.images.uploadPending()
        let task = Task { await model.send() }
        await fulfillment(of: [started], timeout: 3)
        model.deactivate()
        await task.value
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertFalse(model.isSending)
        XCTAssertEqual(model.turns.last?.status, .failed)
        XCTAssertEqual(model.turns.last?.localImages.map(\.id), [imageA])
        XCTAssertEqual(model.turns.last?.localImageData[imageA], Data([1, 2]))
        XCTAssertNotNil(model.turns.last?.idempotencyKey)
    }

    // 这些夹具只使用图片 DTO 的真实字段，url 特意使用外站，发送时不得读取或提交它。
    private func imageFixture(_ id: String) -> [String: Any] {
        ["id": id, "url": "https://untrusted.example/\(id)", "contentType": "image/jpeg"]
    }

    private func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
    }

    private func result(_ turn: [String: Any]) throws -> MockHTTPResponse {
        let payload = try JSONSerialization.data(withJSONObject: chatDetailFixture(turns: [turn]))
        let wire = "event: result\ndata: \(String(decoding: payload, as: UTF8.self))\n\n"
        return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(wire.utf8)])
    }

    private func ready(_ harness: NetworkTestHarness) async -> ChatHistoryModel {
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await model.load()
        await model.refreshCapabilities()
        return model
    }
}

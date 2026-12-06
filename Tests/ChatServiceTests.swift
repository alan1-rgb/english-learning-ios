import Foundation
import XCTest
@testable import EnglishLearning

/// 真实 APIClient → MockURLProtocol 验证路径、鉴权、请求编码和 DTO，避免只测自造的服务替身。
final class ChatServiceTests: XCTestCase {
    func testListDecodesAllFieldsAndKeepsServerUpdatedOrderIncludingTies() async throws {
        let summaries = [
            chatSummaryFixture(id: "new", title: "Z", createdAt: "2026-11-01T00:00:00Z", updatedAt: "2026-12-06T12:00:00Z"),
            chatSummaryFixture(id: "tie-a", title: "Y", updatedAt: "2026-12-05T12:00:00.123Z"),
            chatSummaryFixture(id: "tie-b", title: "B", updatedAt: "2026-12-05T12:00:00.123Z"),
            chatSummaryFixture(id: "old", title: "A", createdAt: "2026-12-04T00:00:00Z", updatedAt: "2026-12-04T12:00:00Z")
        ]
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations")
            XCTAssertNil(request.url?.query, "此接口没有分页或客户端排序参数")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            return try chatJSON(summaries)
        }
        let result = try await chatTestService(harness).conversations()
        XCTAssertEqual(result.map(\.id), ["new", "tie-a", "tie-b", "old"])
        XCTAssertEqual(result.map(\.title), ["Z", "Y", "B", "A"])
        XCTAssertEqual(result.first?.scenarioId, "free")
        XCTAssertEqual(result.first?.scenario, "围绕用户选择的话题自由交流。")
        XCTAssertEqual(result.first?.goal, "自然回应用户的问题。")
        XCTAssertEqual(result.first?.createdAt, "2026-11-01T00:00:00Z")
        XCTAssertEqual(result[1].updatedAt, "2026-12-05T12:00:00.123Z")
    }

    func testServerOrderRemainsAuthoritativeInsteadOfResortingLocally() async throws {
        // 即使夹具的日期顺序异常，也原样使用接口顺序，避免两端采用不同精度或时区排序。
        let harness = try NetworkTestHarness { _ in
            try chatJSON([
                chatSummaryFixture(id: "first", updatedAt: "2026-12-01T00:00:00Z"),
                chatSummaryFixture(id: "second", updatedAt: "2026-12-06T00:00:00Z")
            ])
        }
        let result = try await chatTestService(harness).conversations()
        XCTAssertEqual(result.map(\.id), ["first", "second"])
    }

    func testScenariosAndCapabilitiesUseConversationSubpaths() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            switch request.url?.path {
            case "/api/v1/ai/conversations/scenarios": return try chatJSON(chatScenariosFixture())
            case "/api/v1/ai/conversations/capabilities": return try chatJSON(chatCapabilitiesFixture())
            default: XCTFail("不应请求根 /scenarios 或 /capabilities"); return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = chatTestService(harness)
        let scenarios = try await service.scenarios()
        let capabilities = try await service.capabilities()
        XCTAssertEqual(scenarios.map(\.id), ["free", "coffee"])
        XCTAssertEqual(scenarios[1].title, "咖啡店")
        XCTAssertEqual(scenarios[1].scenario, "点一杯咖啡")
        XCTAssertEqual(scenarios[1].goal, "练习表达偏好")
        XCTAssertTrue(capabilities.configured)
        XCTAssertFalse(capabilities.transcriptionAvailable)
        XCTAssertEqual(capabilities.visionAvailable, false)
        XCTAssertEqual(capabilities.contextRounds, 6)
        XCTAssertEqual(capabilities.maxTextLength, 2_000)
    }

    func testCreateSendsOnlyCamelCaseScenarioAndRequiredIdempotencyKey() async throws {
        let key = UUID()
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["scenarioId"])
            XCTAssertEqual(body["scenarioId"] as? String, "coffee")
            return try chatJSON(chatDetailFixture(scenarioId: "coffee"))
        }
        let detail = try await chatTestService(harness).createConversation(scenarioId: "coffee", idempotencyKey: key)
        XCTAssertEqual(detail.id, chatTestConversationId)
        XCTAssertEqual(detail.scenarioId, "coffee")
        XCTAssertTrue(detail.turns.isEmpty)
        XCTAssertEqual(harness.requests.count, 1, "POST 不隐式重试")
    }

    func testCreateIdempotencyReplayAcceptsExistingHistory() async throws {
        let harness = try NetworkTestHarness { _ in
            try chatJSON(chatDetailFixture(turns: [chatTurnFixture()]))
        }
        let detail = try await chatTestService(harness).createConversation(scenarioId: "free", idempotencyKey: UUID())
        XCTAssertEqual(detail.turns.count, 1, "幂等命中可能返回已有轮次，不能强行要求空会话")
    }

    func testHTTPFailuresAndMalformedListAreNotEmptySuccess() async throws {
        for status in [401, 500, 503] {
            let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: status) }
            do {
                _ = try await chatTestService(harness).conversations()
                XCTFail("HTTP 错误必须进入可重试状态")
            } catch APIError.http(let actual, _, _) { XCTAssertEqual(actual, status) }
            XCTAssertEqual(harness.requests.count, 1)
        }
        let malformed = try NetworkTestHarness { _ in try chatJSON([["id": "missing-fields"]]) }
        do {
            _ = try await chatTestService(malformed).conversations()
            XCTFail("缺少必需字段不能当作空列表")
        } catch APIError.decoding { }
    }

    func testHistoryRequiresRequestedConversationIdentity() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/\(chatTestConversationId)")
            return try chatJSON(chatDetailFixture(id: "another-conversation"))
        }
        do {
            _ = try await chatTestService(harness).conversation(id: chatTestConversationId)
            XCTFail("不应展示另一会话的历史")
        } catch APIError.invalidResponse { }
    }

    func testMediaUsesAuthenticatedLocalPathAndExplicitImageAccept() async throws {
        let bytes = Data([0x01, 0x02, 0x03])
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            XCTAssertNil(request.url?.query)
            let isImage = request.url?.path == "/api/v1/ai/conversations/media/image-1/content"
            if isImage {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/*")
            } else {
                XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/media/audio-1/content")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "audio/*, application/octet-stream")
            }
            return MockHTTPResponse(headers: ["Content-Type": isImage ? "image/png" : "audio/mpeg"], chunks: [bytes])
        }
        let service = chatTestService(harness)
        let audio = try await service.downloadAudio(id: "audio-1")
        defer { try? FileManager.default.removeItem(at: audio) }
        let image = try await service.downloadImage(id: "image-1")
        defer { try? FileManager.default.removeItem(at: image) }
        XCTAssertTrue(audio.isFileURL)
        XCTAssertTrue(image.isFileURL)
        XCTAssertEqual(try Data(contentsOf: audio), bytes)
        XCTAssertEqual(try Data(contentsOf: image), bytes)
    }

    func testUnsafeIDsAndEmptyScenarioNeverReachNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法路径不得发送请求")
            return MockHTTPResponse(statusCode: 200)
        }
        let service = chatTestService(harness)
        for id in ["", "../other", "a?token=x", "a#b", "https://example.invalid", "中文", String(repeating: "a", count: 101)] {
            do { _ = try await service.conversation(id: id); XCTFail("应拒绝非法会话 ID") }
            catch APIError.invalidRequest { }
            do { _ = try await service.downloadAudio(id: id); XCTFail("应拒绝非法音频 ID") }
            catch APIError.invalidRequest { }
            do { _ = try await service.downloadImage(id: id); XCTFail("应拒绝非法图片 ID") }
            catch APIError.invalidRequest { }
        }
        for id in ["", "  \n", String(repeating: "s", count: 65)] {
            do { _ = try await service.createConversation(scenarioId: id, idempotencyKey: UUID()); XCTFail("应拒绝非法场景") }
            catch APIError.invalidRequest { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testOldSessionCannotListCreateReadOrDownloadWithNewAccount() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话不得使用新登录的凭据")
            return MockHTTPResponse(statusCode: 200)
        }
        let service = chatTestService(harness, context: context)
        context.advance()
        let operations: [() async throws -> Void] = [
            { _ = try await service.conversations() },
            { _ = try await service.scenarios() },
            { _ = try await service.capabilities() },
            { _ = try await service.conversation(id: chatTestConversationId) },
            { _ = try await service.createConversation(scenarioId: "free", idempotencyKey: UUID()) },
            { _ = try await service.downloadAudio(id: "audio-1") },
            { _ = try await service.downloadImage(id: "image-1") }
        ]
        for operation in operations {
            do { try await operation(); XCTFail("应取消旧会话请求") }
            catch is CancellationError { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

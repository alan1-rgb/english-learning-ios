import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真正的 APIClient 检查 URL、鉴权、camelCase、幂等键和服务器 DTO，不只测试编码器。
final class SpeakingTasksServiceTests: XCTestCase {
    func testEndpointsDecodeFullTasksAndPostExactBodyWithUUIDAndBearer() async throws {
        let reflection = "  下次说慢一点 🙂\n保留空格与换行。  "
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([speakingTaskJSON(version: 7)]),
            try speakingTasksJSON([speakingCompletionJSON("9223372036854775806")]),
            try speakingTasksJSON(speakingCompletionJSON("9223372036854775807", version: 7, rating: 5, reflection: reflection))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = speakingTasksTestService(harness)
        let tasks = try await service.tasks()
        let history = try await service.completions()
        let key = UUID()
        let result = try await service.complete(taskId: "daily-cafe", body: SpeakingTaskCompletionRequest(
            templateVersion: 7, selfRating: 5, reflection: reflection
        ), key: key)
        let task = try XCTUnwrap(tasks.first)
        XCTAssertEqual(task.id, "daily-cafe")
        XCTAssertEqual(task.version, 7, "客户端传任务返回的版本，不硬编码当前服务端的版本 1")
        XCTAssertEqual(task.category, "生活")
        XCTAssertEqual(task.title, "咖啡店点单")
        XCTAssertEqual(task.scenario, "在咖啡店点单并确认价格。")
        XCTAssertEqual(task.goal, "独立完成点单。")
        XCTAssertEqual(task.patterns, ["I'd like a coffee, please.", "How much is it?", "Thank you."])
        XCTAssertEqual(history.first?.id, "9223372036854775806")
        XCTAssertEqual(history.first?.targetPatterns, "I'd like a coffee, please.\nHow much is it?")
        XCTAssertEqual(result.id, "9223372036854775807")
        XCTAssertEqual(result.taskId, "daily-cafe")
        XCTAssertEqual(result.templateVersion, 7)
        XCTAssertEqual(result.selfRating, 5)
        XCTAssertEqual(result.reflection, reflection)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "POST"])
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/speaking-tasks", "/api/v1/me/speaking-task-completions",
            "/api/v1/speaking-tasks/daily-cafe/completions"
        ])
        for request in harness.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer speaking-test-token")
            XCTAssertNil(request.url?.query)
            if request.httpMethod == "GET" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                XCTAssertNil(request.httpBody)
                XCTAssertNil(request.httpBodyStream)
            }
        }
        let post = try XCTUnwrap(harness.requests.last)
        XCTAssertEqual(post.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
        XCTAssertEqual(post.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(script.postBodies.first)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), Set(["templateVersion", "selfRating", "reflection"]))
        XCTAssertEqual(body["templateVersion"] as? Int, 7)
        XCTAssertEqual(body["selfRating"] as? Int, 5)
        XCTAssertEqual(body["reflection"] as? String, reflection)
    }

    func testHistoryParsesFractionsOffsetsNullAndMissingOptionalFields() async throws {
        var empty = speakingCompletionJSON("301", reflection: "", createdAt: "2026-12-06T10:00:00Z")
        empty["targetPatterns"] = NSNull()
        var missing = speakingCompletionJSON("302", createdAt: "2026-12-06T11:00:00+01:00")
        missing.removeValue(forKey: "reflection")
        missing.removeValue(forKey: "targetPatterns")
        var null = speakingCompletionJSON("303", createdAt: "2026-12-06T10:00:00.125Z")
        null["reflection"] = NSNull()
        let whitespace = speakingCompletionJSON("304", reflection: "  \n ", createdAt: "unrecognized")
        let response = try speakingTasksJSON([empty, missing, null, whitespace])
        let harness = try NetworkTestHarness { _ in response }
        let records = try await speakingTasksTestService(harness).completions()
        XCTAssertEqual(records.count, 4)
        XCTAssertEqual(records[0].date, records[1].date, "相同时刻不因时区写法不同而改变")
        let first = try XCTUnwrap(records[0].date)
        let fractional = try XCTUnwrap(records[2].date)
        XCTAssertEqual(fractional.timeIntervalSince(first), 0.125, accuracy: 0.001)
        XCTAssertNil(records[0].targetPatterns)
        XCTAssertNil(records[1].targetPatterns)
        XCTAssertNil(records[1].reflection)
        XCTAssertNil(records[2].reflection)
        XCTAssertEqual(Array(records.prefix(3)).map(\.reflectionText), Array(repeating: "未填写复盘笔记", count: 3))
        XCTAssertEqual(records[3].reflectionText, "  \n ", "与 Web 一样保留非空的空白笔记原文")
        XCTAssertNil(records[3].date)
        XCTAssertEqual(records[3].createdAt, "unrecognized")
    }

    func testInvalidSlugRatingAndUTF16LengthAreRejectedBeforeNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法输入不应发送请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = speakingTasksTestService(harness)
        for id in ["", "../daily-cafe", "daily/cafe", "daily?x=1", "daily%2Fcafe", "口语", " daily-cafe"] {
            do {
                _ = try await service.complete(taskId: id, body: SpeakingTaskCompletionRequest(
                    templateVersion: 1, selfRating: 3, reflection: ""
                ), key: UUID())
                XCTFail("应拒绝非法路径")
            } catch APIError.invalidRequest { } catch { XCTFail("错误类型不符：\(error)") }
        }
        for body in [
            SpeakingTaskCompletionRequest(templateVersion: 1, selfRating: 0, reflection: ""),
            SpeakingTaskCompletionRequest(templateVersion: 1, selfRating: 6, reflection: ""),
            SpeakingTaskCompletionRequest(templateVersion: 1, selfRating: 3, reflection: String(repeating: "🙂", count: 1_001))
        ] {
            do {
                _ = try await service.complete(taskId: "daily-cafe", body: body, key: UUID())
                XCTFail("应拒绝非法自评或超长笔记")
            } catch APIError.invalidRequest { } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testOldSessionCannotReadOrWriteUsingNewAccountToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try speakingTasksJSON([speakingTaskJSON()])
        }
        let client = speakingTasksTestClient(harness, context: context, store: store)
        let service = SpeakingTasksService(client: client)
        await store.setToken("account-b")
        context.advance()
        let requests: [() async throws -> Void] = [
            { _ = try await service.tasks() },
            { _ = try await service.completions() },
            { _ = try await service.complete(taskId: "daily-cafe", body: SpeakingTaskCompletionRequest(
                templateVersion: 1, selfRating: 3, reflection: ""
            ), key: UUID()) },
            { _ = try await service.ttsService.status() }
        ]
        for request in requests {
            do { try await request(); XCTFail("旧会话应该取消") }
            catch is CancellationError { } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        let tasks = try await SpeakingTasksService(client: client).tasks()
        XCTAssertEqual(tasks.first?.id, "daily-cafe")
        XCTAssertEqual(harness.requests.count, 1)
    }
}

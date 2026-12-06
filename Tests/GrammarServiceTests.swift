import Foundation
import XCTest
@testable import EnglishLearning

/// 从服务的公开入口验证四个接口，路径、鉴权和 JSON 编解码都由生产 APIClient 完成。
final class GrammarServiceTests: XCTestCase {
    func testFourEndpointsUseBearerExactPathsAndAnswerOnlyPostWithHeaders() async throws {
        let pointId = "9223372036854775806"
        let exerciseId = "9223372036854775805"
        let key = UUID()
        let answer = "  goes & 中文\n"
        let script = GrammarResponseScript([
            try grammarJSON([grammarPointSummary(pointId)]),
            try grammarJSON(grammarPoint(pointId, exercises: [grammarExercise(exerciseId, version: 7)])),
            try grammarJSON([grammarSummary(pointId, first: 3, correct: 2)]),
            try grammarJSON(grammarAttempt("9223372036854775804", exerciseId: exerciseId,
                                           version: 7, answer: answer), status: 201)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = grammarTestService(harness)
        let points = try await service.points()
        let point = try await service.point(id: pointId)
        let summaries = try await service.summary()
        let attempt = try await service.submit(exerciseId: exerciseId, answer: answer, version: 7, key: key)
        XCTAssertEqual(points.first?.id, pointId)
        XCTAssertEqual(point.id, pointId)
        XCTAssertEqual(point.exercises.first?.id, exerciseId)
        XCTAssertEqual(summaries.first?.pointId, pointId)
        XCTAssertEqual(attempt.id, "9223372036854775804")
        XCTAssertEqual(attempt.exerciseId, exerciseId)
        XCTAssertEqual(attempt.exerciseVersion, 7)
        XCTAssertEqual(attempt.answer, answer)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "GET", "POST"])
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/grammar-points", "/api/v1/grammar-points/\(pointId)",
            "/api/v1/me/grammar/summary", "/api/v1/grammar-exercises/\(exerciseId)/attempts"
        ])
        for request in harness.requests {
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer grammar-test-token")
            XCTAssertNil(request.url?.query, "答案、版本与凭据不能放进 URL 查询参数")
            if request.httpMethod == "GET" {
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Exercise-Version"))
                XCTAssertNil(request.httpBody)
                XCTAssertNil(request.httpBodyStream)
            }
        }
        let post = try XCTUnwrap(harness.requests.last)
        XCTAssertEqual(post.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
        XCTAssertEqual(post.value(forHTTPHeaderField: "X-Exercise-Version"), "7")
        XCTAssertEqual(script.postBodies, [["answer": answer]], "正文只能包含答案，不能夹带客户端判分或首答标记")
    }

    func testDetailDecodesFullDTOAndEveryExerciseTypeWithoutLosingServerFields() async throws {
        let types: [String] = ["CHOICE", "FILL", "ORDER", "CORRECT", "FUTURE_TYPE"]
        // 先确定题目 ID 和历史的类型，再构造题目，避免 enumerated/map 内嵌多层 JSON 调用。
        // 历史仍使用默认版本 1，与题目版本 8 不同，用来验证服务器字段不会被客户端改写。
        var exercises: [[String: Any]] = []
        for (index, type) in types.enumerated() {
            let exerciseId: String = String(101 + index)
            let attempt: [String: Any] = grammarAttempt(exerciseId: exerciseId, first: false)
            let history: [[String: Any]] = [attempt]
            let exercise: [String: Any] = grammarExercise(exerciseId, type: type, version: 8,
                                                         options: ["go", "goes"], history: history)
            exercises.append(exercise)
        }
        let pointJSON: [String: Any] = grammarPoint(exercises: exercises)
        let harness = try NetworkTestHarness { _ in try grammarJSON(pointJSON) }
        let point = try await grammarTestService(harness).point(id: "42")
        XCTAssertEqual(point.category, "时态")
        XCTAssertEqual(point.title, "一般现在时")
        XCTAssertEqual(point.explanation, "描述经常发生的动作。")
        XCTAssertEqual(point.commonMistakes, "注意第三人称单数。")
        XCTAssertEqual(point.examples.count, 1)
        XCTAssertEqual(point.examples.first?.text, "She goes to school.")
        XCTAssertEqual(point.examples.first?.translation, "她去上学。")
        XCTAssertEqual(point.exercises.map(\.type), types)
        XCTAssertEqual(point.exercises.map(\.typeTitle), ["选择", "填空", "排序", "改错", "FUTURE_TYPE"])
        let exercise = try XCTUnwrap(point.exercises.first)
        XCTAssertEqual(exercise.prompt, "She ___ to school.")
        XCTAssertEqual(exercise.version, 8)
        XCTAssertEqual(exercise.options, ["go", "goes"])
        let attempt = try XCTUnwrap(exercise.history.first)
        XCTAssertTrue(attempt.correct)
        XCTAssertFalse(attempt.firstAttempt, "当前题版本与历史版本不同，也必须保留服务端的首答标记")
        XCTAssertEqual(attempt.exerciseVersion, 1)
        XCTAssertEqual(attempt.expectedAnswer, "goes")
        XCTAssertEqual(attempt.explanation, "第三人称单数使用 goes。")
        XCTAssertEqual(attempt.createdAt, "2026-12-06T10:00:00Z")
        XCTAssertEqual(attempt.resultText, "正确")
        XCTAssertEqual(attempt.attemptText, "重试")
    }

    func testNullableAndMissingOptionalFieldsDecodeThroughClient() async throws {
        // NSNull 表示服务器明确返回 null；删除键则模拟旧部署省略可选字段。
        for explicitNull in [true, false] {
            var attempt = grammarAttempt(correct: false)
            var point = grammarPoint()
            var example: [String: Any] = ["text": "Example", "translation": NSNull()]
            for key in ["expectedAnswer", "explanation"] {
                if explicitNull { attempt[key] = NSNull() } else { attempt.removeValue(forKey: key) }
            }
            for key in ["explanation", "commonMistakes"] {
                if explicitNull { point[key] = NSNull() } else { point.removeValue(forKey: key) }
            }
            if !explicitNull { example.removeValue(forKey: "translation") }
            point["examples"] = [example]
            point["exercises"] = [grammarExercise(history: [attempt])]
            let response = try grammarJSON(point)
            let harness = try NetworkTestHarness { _ in response }
            let decoded = try await grammarTestService(harness).point(id: "42")
            XCTAssertNil(decoded.explanation)
            XCTAssertNil(decoded.commonMistakes)
            XCTAssertNil(decoded.examples.first?.translation)
            let history = try XCTUnwrap(decoded.exercises.first?.history.first)
            XCTAssertNil(history.expectedAnswer)
            XCTAssertNil(history.explanation)
            XCTAssertEqual(history.resultText, "错误")
            XCTAssertEqual(history.attemptText, "首答")
        }
    }

    func testSummaryDecodesInt64CountsAndUsesServerPointID() async throws {
        let count: Int64 = 4_294_967_296
        let harness = try NetworkTestHarness { _ in
            try grammarJSON([grammarSummary("9223372036854775806", first: count, correct: count,
                                            retries: count + 1, retryCorrect: count)])
        }
        let summaries = try await grammarTestService(harness).summary()
        let summary = try XCTUnwrap(summaries.first)
        XCTAssertEqual(summary.pointId, "9223372036854775806")
        XCTAssertEqual(summary.category, "汇总中的类别")
        XCTAssertEqual(summary.title, "汇总中的标题")
        XCTAssertEqual(summary.firstAttempts, count)
        XCTAssertEqual(summary.firstCorrect, count)
        XCTAssertEqual(summary.retries, count + 1)
        XCTAssertEqual(summary.retryCorrect, count)
    }

    func testInvalidDecimalIDsAreRejectedBeforeAnyRequest() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法 ID 不能进入网络层")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = grammarTestService(harness)
        for id in ["", "../42", "42/attempts", "42?x=1", "-1", "1.5", "１２", " 42", "42\n"] {
            do {
                _ = try await service.point(id: id)
                XCTFail("详情接口应拒绝非法 ID：\(id)")
            } catch APIError.invalidRequest { } catch { XCTFail("错误类型不符：\(error)") }
            do {
                _ = try await service.submit(exerciseId: id, answer: "answer", version: 1, key: UUID())
                XCTFail("提交接口应拒绝非法 ID：\(id)")
            } catch APIError.invalidRequest { } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testOldSessionCannotBorrowNewAccountForAnyGrammarEndpoint() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try grammarJSON([grammarPointSummary()])
        }
        let client = grammarTestClient(harness, context: context, store: store)
        let oldService = GrammarService(client: client)
        await store.setToken("account-b")
        context.advance()
        let requests: [() async throws -> Void] = [
            { _ = try await oldService.points() },
            { _ = try await oldService.point(id: "42") },
            { _ = try await oldService.summary() },
            { _ = try await oldService.submit(exerciseId: "101", answer: "goes", version: 1, key: UUID()) }
        ]
        for request in requests {
            do {
                try await request()
                XCTFail("旧会话应在读取新 token 前取消")
            } catch is CancellationError { } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        let points = try await GrammarService(client: client).points()
        XCTAssertEqual(points.first?.id, "42")
        XCTAssertEqual(harness.requests.count, 1)
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class DictationServiceTests: XCTestCase {
    func testSubmissionUsesExactCamelCaseBodyBearerAndStableIdempotencyKey() async throws {
        let submission = DictationSubmission(contentVersion: 3, sentenceIndex: 0, answer: "  hello world  ")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/lessons/10/dictation-attempts")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dictation-test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), submission.idempotencyKey.uuidString)
            XCTAssertFalse(request.httpShouldHandleCookies)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["contentVersion", "sentenceIndex", "answer"])
            XCTAssertEqual(body["contentVersion"] as? Int, 3)
            XCTAssertEqual(body["sentenceIndex"] as? Int, 0)
            XCTAssertEqual(body["answer"] as? String, "  hello world  ", "判空可以 trim，但提交不得改写答案")
            return MockHTTPResponse(statusCode: 201, chunks: [try dictationAttemptData()])
        }
        let service = DictationService(client: dictationTestClient(harness))
        let first = try await service.submit(lessonId: "10", submission: submission)
        let replay = try await service.submit(lessonId: "10", submission: submission)
        XCTAssertEqual(first, replay)
        XCTAssertEqual(first.id, "9007199254740993")
        XCTAssertEqual(first.expectedText, "Hello, world!")
        XCTAssertTrue(first.correct)
        XCTAssertTrue(first.firstAttempt)
        XCTAssertEqual(first.diff.count, 2, "正确答案也保留 MATCH 项")
        XCTAssertEqual(first.createdAt, "2026-12-06T12:00:00.123Z")
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testNewLogicalSubmissionsGenerateDistinctContractCompatibleKeys() {
        var keys = Set<String>()
        for _ in 0..<100 {
            let submission = DictationSubmission(contentVersion: 1, sentenceIndex: 0, answer: "hello")
            let key = submission.idempotencyKey.uuidString
            XCTAssertNotNil(key.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression))
            XCTAssertTrue(keys.insert(key).inserted)
        }
    }

    func testValidationRejectsInvalidIDsVersionsIndicesAndUTF16LengthsBeforeNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法参数不得到达网络")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = DictationService(client: dictationTestClient(harness))
        for id in ["", "0", "-1", "../10", "10?x=1", "１２", "9223372036854775808"] {
            await assertInvalid {
                _ = try await service.submit(lessonId: id, submission: DictationSubmission(contentVersion: 1, sentenceIndex: 0, answer: "a"))
            }
            await assertInvalid { _ = try await service.history(lessonId: id) }
        }
        let cases: [(Int, Int, String)] = [
            (0, 0, "a"), (101, 0, "a"), (1, -1, "a"), (1, 200, "a"),
            (1, 0, ""), (1, 0, " \n\t"), (1, 0, String(repeating: "a", count: 1_001)),
            (1, 0, String(repeating: "😀", count: 501))
        ]
        for (version, index, answer) in cases {
            await assertInvalid {
                _ = try await service.submit(lessonId: "10", submission: DictationSubmission(
                    contentVersion: version, sentenceIndex: index, answer: answer
                ))
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testInclusiveBoundsAccept1000UTF16UnitsAndMaximumVersionAndIndex() async throws {
        let harness = try NetworkTestHarness { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            return MockHTTPResponse(chunks: [try dictationAttemptData(
                version: try XCTUnwrap(body["contentVersion"] as? Int),
                index: try XCTUnwrap(body["sentenceIndex"] as? Int),
                answer: try XCTUnwrap(body["answer"] as? String)
            )])
        }
        let service = DictationService(client: dictationTestClient(harness))
        for (version, index, answer) in [(1, 0, "a"), (100, 199, String(repeating: "😀", count: 500))] {
            let result = try await service.submit(lessonId: "9223372036854775807", submission: DictationSubmission(
                contentVersion: version, sentenceIndex: index, answer: answer
            ))
            XCTAssertEqual(result.contentVersion, version)
            XCTAssertEqual(result.sentenceIndex, index)
            XCTAssertEqual(result.answer, answer)
        }
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testConflictPreservesStatusCodeAndBusinessCodeWithoutAutomaticRetry() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 409, chunks: [Data(#"{"code":"IDEMPOTENCY_CONFLICT","message":"参数冲突"}"#.utf8)])
        }
        do {
            _ = try await DictationService(client: dictationTestClient(harness)).submit(
                lessonId: "10", submission: DictationSubmission(contentVersion: 3, sentenceIndex: 0, answer: "hello")
            )
            XCTFail("409 必须作为错误返回")
        } catch APIError.http(let status, let code, let message) {
            XCTAssertEqual(status, 409)
            XCTAssertEqual(code, "IDEMPOTENCY_CONFLICT")
            XCTAssertEqual(message, "参数冲突")
        }
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testHistoryAndSummaryDecodeServerOrderVersionsAndGlobalCounts() async throws {
        let newest = try dictationAttemptData(id: "9223372036854775806", version: 3, index: 199, firstAttempt: false)
        let older = try dictationAttemptData(id: "9007199254740993", version: 2, index: 0, correct: false, createdAt: "2026-12-05T12:00:00Z")
        let historyData = Data("[".utf8) + newest + Data(",".utf8) + older + Data("]".utf8)
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            switch request.url?.path {
            case "/api/v1/lessons/10/dictation-attempts": return MockHTTPResponse(chunks: [historyData])
            case "/api/v1/me/listening/summary":
                return MockHTTPResponse(chunks: [Data(#"{"firstAttempts":200,"firstCorrect":123,"retries":50}"#.utf8)])
            default: XCTFail("意外路径"); return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = DictationService(client: dictationTestClient(harness))
        let history = try await service.history(lessonId: "10")
        let summary = try await service.summary()
        XCTAssertEqual(history.map(\.id), ["9223372036854775806", "9007199254740993"])
        XCTAssertEqual(history.map(\.contentVersion), [3, 2])
        XCTAssertEqual(history.map(\.sentenceIndex), [199, 0])
        XCTAssertEqual(history.map(\.firstAttempt), [false, true])
        XCTAssertEqual(history.map(\.correct), [true, false])
        XCTAssertFalse(history[0].createdAtText.isEmpty)
        XCTAssertFalse(history[1].createdAtText.isEmpty)
        XCTAssertEqual(summary, DictationSummary(firstAttempts: 200, firstCorrect: 123, retries: 50))
    }

    func testEmptyHistoryAndZeroSummaryAreValidButMalformedResponsesAreNotEmptyStates() async throws {
        let counter = DictationRequestCounter()
        let harness = try NetworkTestHarness { _ in
            switch counter.next() {
            case 1: return MockHTTPResponse(chunks: [Data("[]".utf8)])
            case 2: return MockHTTPResponse(chunks: [Data(#"{"firstAttempts":0,"firstCorrect":0,"retries":0}"#.utf8)])
            default: return MockHTTPResponse(chunks: [Data("{}".utf8)])
            }
        }
        let service = DictationService(client: dictationTestClient(harness))
        let history = try await service.history(lessonId: "10")
        let summary = try await service.summary()
        XCTAssertTrue(history.isEmpty)
        XCTAssertEqual(summary, DictationSummary(firstAttempts: 0, firstCorrect: 0, retries: 0))
        do { _ = try await service.history(lessonId: "10"); XCTFail("损坏的历史不能伪装成空数组") }
        catch APIError.decoding { }
        do { _ = try await service.summary(); XCTFail("缺字段不能伪装成零统计") }
        catch APIError.decoding { }
    }

    func testSessionSwitchCancelsAllOldEndpointsIncludingDerivedServices() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话不能发送请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let client = dictationTestClient(harness, context: context).scopedToCurrentSession()
        context.advance()
        let service = DictationService(client: client)
        let calls: [() async throws -> Void] = [
            { _ = try await service.history(lessonId: "10") },
            { _ = try await service.summary() },
            { _ = try await service.submit(lessonId: "10", submission: DictationSubmission(contentVersion: 3, sentenceIndex: 0, answer: "hello")) }
        ]
        for call in calls {
            do { try await call(); XCTFail("旧服务应取消") }
            catch is CancellationError { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    private func assertInvalid(_ operation: () async throws -> Void,
                               file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("应拒绝非法参数", file: file, line: line) }
        catch APIError.invalidRequest { }
        catch { XCTFail("意外错误：\(error)", file: file, line: line) }
    }
}

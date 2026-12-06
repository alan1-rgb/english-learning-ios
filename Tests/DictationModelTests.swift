import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真实服务加 mock 网络覆盖页面状态迁移；不将 POST 替换成直接返回成功的闭包。
@MainActor
final class DictationModelTests: XCTestCase {
    func testSuccessUsesServerJudgmentAndRequiresExplicitNewRoundWithNewKey() async throws {
        let posts = DictationRequestCounter()
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "POST" {
                let count = posts.next()
                // 故意让答案与本地原文不同但服务器判正确，验证客户端没有自行重新判分。
                return MockHTTPResponse(chunks: [try dictationAttemptData(
                    id: String(count), answer: "server decides", correct: true, firstAttempt: count == 1
                )])
            }
            return dictationRefreshResponse(request)
        }
        let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
        model.updateAnswer("server decides")
        await model.submit()
        XCTAssertEqual(model.result?.correct, true)
        XCTAssertEqual(model.result?.firstAttempt, true)
        XCTAssertEqual(model.result?.expectedText, "Hello, world!")
        XCTAssertNil(model.pending)
        XCTAssertFalse(model.canEdit)
        await model.submit()
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, 1)
        XCTAssertEqual(model.summary, DictationSummary(firstAttempts: 10, firstCorrect: 6, retries: 2))
        model.retrySentence()
        XCTAssertTrue(model.canEdit)
        XCTAssertNil(model.result)
        XCTAssertEqual(model.answer, "")
        model.updateAnswer("hello world")
        await model.submit()
        XCTAssertEqual(model.result?.firstAttempt, false, "重试是否首答仍由服务器决定")
        let keys = harness.requests.filter { $0.httpMethod == "POST" }.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 2)
        XCTAssertNotEqual(keys.first, keys.last)
    }

    func testUncertainFailuresFreezeBodyAndRetrySameKey() async throws {
        // 408/429 虽然属于 4xx，也必须保留请求身份；解码失败同样可能发生在服务器保存之后。
        for failure in ["network", "503", "408", "429", "malformed"] {
            let posts = DictationRequestCounter()
            let harness = try NetworkTestHarness { request in
                guard request.httpMethod == "POST" else { return dictationRefreshResponse(request) }
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(body["answer"] as? String, "  hello world  ")
                XCTAssertEqual(body["sentenceIndex"] as? Int, 0)
                XCTAssertEqual(body["contentVersion"] as? Int, 3)
                if posts.next() == 1 {
                    if failure == "network" { throw URLError(.timedOut) }
                    if failure == "malformed" { return MockHTTPResponse(chunks: [Data("{}".utf8)]) }
                    return MockHTTPResponse(statusCode: Int(failure) ?? 500)
                }
                return MockHTTPResponse(chunks: [try dictationAttemptData()])
            }
            let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
            model.updateAnswer("  hello world  ")
            await model.submit()
            let original = try XCTUnwrap(model.pending)
            XCTAssertNil(model.result)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertFalse(model.canEdit)
            XCTAssertFalse(model.canSelect)
            model.updateAnswer("changed")
            model.selectSentence(1)
            model.retrySentence()
            XCTAssertEqual(model.answer, "  hello world  ")
            XCTAssertEqual(model.sentenceIndex, 0)
            XCTAssertEqual(model.pending, original)
            await model.submit()
            XCTAssertNotNil(model.result)
            XCTAssertNil(model.pending)
            let requests = harness.requests.filter { $0.httpMethod == "POST" }
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key") },
                           [original.idempotencyKey.uuidString, original.idempotencyKey.uuidString])
        }
    }

    func testIdempotencyConflictClearsRoundAndNextSubmissionUsesNewKey() async throws {
        let posts = DictationRequestCounter()
        let harness = try NetworkTestHarness { request in
            guard request.httpMethod == "POST" else { return dictationRefreshResponse(request) }
            if posts.next() == 1 {
                return MockHTTPResponse(statusCode: 409, chunks: [Data(#"{"code":"IDEMPOTENCY_CONFLICT","message":"conflict"}"#.utf8)])
            }
            return MockHTTPResponse(chunks: [try dictationAttemptData(firstAttempt: false)])
        }
        let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
        model.updateAnswer("hello")
        await model.submit()
        XCTAssertTrue(model.canEdit)
        XCTAssertTrue(model.canSelect)
        XCTAssertEqual(model.answer, "")
        XCTAssertNil(model.pending)
        XCTAssertNil(model.result)
        XCTAssertTrue(model.errorMessage?.contains("已重新开始") == true)
        XCTAssertFalse(model.canSubmit)
        model.updateAnswer("  hello world  ")
        await model.submit()
        XCTAssertEqual(model.result?.firstAttempt, false)
        let requests = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(requests.count, 2)
        XCTAssertNotEqual(requests[0].value(forHTTPHeaderField: "Idempotency-Key"),
                          requests[1].value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testOtherDefinitiveClientErrorsKeepAnswerEditableAndDoNotClaimKeyConflict() async throws {
        for (status, code) in [(400, "NO_DICTATION_WORDS"), (404, "LESSON_NOT_FOUND"), (409, "CONTENT_VERSION_CONFLICT")] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(statusCode: status, chunks: [try JSONSerialization.data(withJSONObject: ["code": code, "message": "请求被拒绝"])])
            }
            let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
            model.updateAnswer("my answer")
            await model.submit()
            XCTAssertNil(model.pending)
            XCTAssertNil(model.result)
            XCTAssertTrue(model.canEdit)
            XCTAssertEqual(model.answer, "my answer")
            XCTAssertFalse(model.errorMessage?.contains("已重新开始") == true)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testInFlightSubmitRejectsDoubleTapEditingAndSelectionAndCancellationRetainsKey() async throws {
        let started = expectation(description: "提交已进入 mock 网络")
        let harness = try NetworkTestHarness { _ in
            started.fulfill()
            return MockHTTPResponse(keepsConnectionOpen: true)
        }
        let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
        model.updateAnswer("hello")
        let task = Task { await model.submit() }
        // 即使等待或后续解包失败，也取消保持连接的 mock 请求，避免测试泄露后台任务。
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 2)
        let original = try XCTUnwrap(model.pending)
        XCTAssertTrue(model.isSubmitting)
        await model.submit()
        model.updateAnswer("changed")
        model.selectSentence(1)
        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertEqual(model.answer, "hello")
        XCTAssertEqual(model.sentenceIndex, 0)
        task.cancel()
        await task.value
        XCTAssertFalse(model.isSubmitting)
        XCTAssertEqual(model.pending, original, "取消客户端请求不能证明服务器没有保存")
        XCTAssertNil(model.result)
    }

    func testSuccessfulSubmissionSurvivesHistoryAndSummaryRefreshFailure() async throws {
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "POST" { return MockHTTPResponse(chunks: [try dictationAttemptData()]) }
            return MockHTTPResponse(statusCode: 503)
        }
        let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
        model.updateAnswer("  hello world  ")
        await model.submit()
        XCTAssertNotNil(model.result)
        XCTAssertNil(model.pending)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.history.map(\.id), ["9007199254740993"])
        XCTAssertNotNil(model.historyError)
        XCTAssertNotNil(model.summaryError)
        XCTAssertNil(model.summary, "读取失败不能显示成零统计")
        XCTAssertFalse(model.isLoadingHistory)
        XCTAssertFalse(model.isLoadingSummary)
    }

    func testMismatchedSuccessTargetRemainsUnconfirmed() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [try dictationAttemptData(version: 2, index: 1)]) }
        let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
        model.updateAnswer("hello")
        await model.submit()
        XCTAssertNil(model.result)
        XCTAssertNotNil(model.pending)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testChangingSentenceHidesPreviousResultAndSubmitsOriginalZeroBasedIndex() async throws {
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "POST" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                let index = try XCTUnwrap(body["sentenceIndex"] as? Int)
                return MockHTTPResponse(chunks: [try dictationAttemptData(index: index)])
            }
            return dictationRefreshResponse(request)
        }
        let model = DictationModel(lesson: dictationTestLesson(), service: DictationService(client: dictationTestClient(harness)))
        model.updateAnswer("hello")
        await model.submit()
        XCTAssertNotNil(model.result)
        model.selectSentence(1)
        XCTAssertEqual(model.sentenceIndex, 1)
        XCTAssertNil(model.result)
        XCTAssertEqual(model.answer, "")
        model.selectSentence(-1)
        model.selectSentence(200)
        XCTAssertEqual(model.sentenceIndex, 1)
        model.updateAnswer("Good morning")
        await model.submit()
        XCTAssertEqual(model.result?.sentenceIndex, 1)
    }

    func testInvalidOrEmptyLessonAndBlankOrLongAnswerCannotSubmit() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("不可作答的页面不应提交")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = DictationService(client: dictationTestClient(harness))
        for lesson in [dictationTestLesson(version: 0), dictationTestLesson(version: 101), dictationTestLesson(sentences: [])] {
            let model = DictationModel(lesson: lesson, service: service)
            model.updateAnswer("hello")
            XCTAssertFalse(model.canSubmit)
            await model.submit()
        }
        let model = DictationModel(lesson: dictationTestLesson(), service: service)
        for answer in ["", " \n\t", String(repeating: "😀", count: 501)] {
            model.updateAnswer(answer)
            XCTAssertFalse(model.canSubmit)
            await model.submit()
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

/// GET 固定夹具的统计故意与本课历史不同，证明页面没有从本课历史自行推算全局汇总。
private func dictationRefreshResponse(_ request: URLRequest) -> MockHTTPResponse {
    if request.url?.path == "/api/v1/me/listening/summary" {
        return MockHTTPResponse(chunks: [Data(#"{"firstAttempts":10,"firstCorrect":6,"retries":2}"#.utf8)])
    }
    return MockHTTPResponse(chunks: [Data("[]".utf8)])
}

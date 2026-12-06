import Foundation
import XCTest
@testable import EnglishLearning

/// 详情从列表已加载的任务开始；所有提交与刷新均经过真实服务和 URLProtocol。
@MainActor
final class SpeakingTaskDetailModelTests: XCTestCase {
    func testSuccessUsesTaskVersionAndServerReceiptThenNewCompletionUsesNewKey() async throws {
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON(speakingCompletionJSON("301", version: 7, rating: 4, reflection: "服务端回执")),
            try speakingTasksJSON(speakingCompletionJSON("302", version: 7))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        var results: [SpeakingTaskCompletion] = []
        let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(version: 7), service: speakingTasksTestService(harness)) {
            results.append($0)
        }
        XCTAssertEqual(model.selfRating, 3)
        XCTAssertEqual(model.reflection, "")
        XCTAssertTrue(model.canSubmit, "空复盘合法，自评默认 3")
        let original = "  我想练习 🙂\n保留换行。  "
        model.updateRating(5)
        model.updateReflection(original)
        let saved = await model.submit()
        XCTAssertTrue(saved)
        XCTAssertEqual(results.first?.selfRating, 4, "用服务端回执合并历史，不能伪造本地完成记录")
        XCTAssertEqual(results.first?.reflection, "服务端回执")
        XCTAssertEqual(model.notice, "已保存本次口语练习。自评由你填写，不是自动评分。")
        XCTAssertEqual(model.reflection, "")
        XCTAssertEqual(model.selfRating, 3)
        XCTAssertFalse(model.hasPendingCompletion)
        XCTAssertFalse(model.isSubmitting)
        XCTAssertTrue(model.canEdit)
        let second = await model.submit()
        XCTAssertTrue(second)
        XCTAssertEqual(results.map(\.id), ["301", "302"])
        let keys = try harness.requests.map { request in
            try XCTUnwrap(UUID(uuidString: XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))))
        }
        XCTAssertEqual(Set(keys).count, 2)
        let bodies = try script.postBodies.map { try JSONDecoder().decode(CompletionBody.self, from: $0) }
        XCTAssertEqual(bodies, [CompletionBody(templateVersion: 7, selfRating: 5, reflection: original),
                                CompletionBody(templateVersion: 7, selfRating: 3, reflection: "")])
        let unnecessaryRetry = await model.retryPending()
        XCTAssertFalse(unnecessaryRetry)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testUncertainErrorsLockDraftAndRetrySameBodyAndKey() async throws {
        // 这些失败都不能证明服务器未写入；包括传输断线、5xx 和无法解析的 2xx 正文。
        for failure in [MockHTTPResponse(error: URLError(.networkConnectionLost)),
                        MockHTTPResponse(statusCode: 500), MockHTTPResponse(chunks: [Data("{".utf8)])] {
            let script = SpeakingTasksResponseScript([failure, try speakingTasksJSON(speakingCompletionJSON(version: 7))])
            let harness = try NetworkTestHarness(handler: script.handle)
            var count = 0
            let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(version: 7), service: speakingTasksTestService(harness)) { _ in
                count += 1
            }
            model.updateRating(1)
            model.updateReflection("  原文\n🙂 ")
            let saved = await model.submit()
            XCTAssertFalse(saved)
            XCTAssertTrue(model.hasPendingCompletion)
            XCTAssertFalse(model.canEdit)
            XCTAssertFalse(model.canRefresh)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertEqual(count, 0)
            model.updateRating(5)
            model.updateReflection("修改后的文本")
            await model.refresh()
            let duplicate = await model.submit()
            XCTAssertFalse(duplicate)
            XCTAssertEqual(model.selfRating, 1)
            XCTAssertEqual(model.reflection, "  原文\n🙂 ")
            XCTAssertEqual(harness.requests.count, 1)
            let recovered = await model.retryPending()
            XCTAssertTrue(recovered)
            XCTAssertEqual(count, 1)
            XCTAssertFalse(model.hasPendingCompletion)
            XCTAssertNil(model.errorMessage)
            XCTAssertTrue(model.canEdit)
            XCTAssertEqual(script.postBodies.count, 2)
            let firstBody = try JSONDecoder().decode(CompletionBody.self, from: script.postBodies[0])
            let retriedBody = try JSONDecoder().decode(CompletionBody.self, from: script.postBodies[1])
            XCTAssertEqual(firstBody, retriedBody)
            XCTAssertEqual(firstBody.templateVersion, 7)
            XCTAssertEqual(firstBody.selfRating, 1)
            XCTAssertEqual(firstBody.reflection, "  原文\n🙂 ")
            let key = try XCTUnwrap(harness.requests.first?.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertNotNil(UUID(uuidString: key))
            XCTAssertEqual(harness.requests.last?.value(forHTTPHeaderField: "Idempotency-Key"), key)
        }
    }

    func testConcurrentClicksAndEditingAreBlockedAndCancelledSubmissionRetainsKey() async throws {
        let started = expectation(description: "提交已挂起")
        let stopped = expectation(description: "取消后连接已关闭")
        let script = SpeakingTasksResponseScript([
            MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() }),
            try speakingTasksJSON(speakingCompletionJSON())
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(), service: speakingTasksTestService(harness)) { _ in }
        model.updateReflection("原始草稿")
        let sending = Task { await model.submit() }
        defer { sending.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isSubmitting)
        XCTAssertFalse(model.canEdit)
        XCTAssertFalse(model.canSubmit)
        model.updateReflection("另一份草稿")
        model.updateRating(1)
        let duplicate = await model.submit()
        let earlyRetry = await model.retryPending()
        await model.refresh()
        XCTAssertFalse(duplicate)
        XCTAssertFalse(earlyRetry)
        XCTAssertEqual(model.reflection, "原始草稿")
        XCTAssertEqual(model.selfRating, 3)
        XCTAssertEqual(harness.requests.count, 1)
        sending.cancel()
        let cancelled = await sending.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(cancelled)
        XCTAssertFalse(model.isSubmitting)
        XCTAssertTrue(model.hasPendingCompletion)
        let retry = await model.retryPending()
        XCTAssertTrue(retry)
        XCTAssertEqual(harness.requests.count, 2)
        let keys = harness.requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertNotNil(keys[0])
        XCTAssertEqual(keys[0], keys[1])
    }

    func testUTF16BoundaryAndRatingRangeAllowEmptyButNeverTruncate() async throws {
        let script = SpeakingTasksResponseScript([try speakingTasksJSON(speakingCompletionJSON())])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(), service: speakingTasksTestService(harness)) { _ in }
        for rating in [0, 6] {
            model.updateRating(rating)
            XCTAssertFalse(model.canSubmit)
            let invalid = await model.submit()
            XCTAssertFalse(invalid)
        }
        model.updateRating(1)
        XCTAssertTrue(model.canSubmit)
        model.updateRating(5)
        XCTAssertTrue(model.canSubmit)
        let boundary = String(repeating: "🙂", count: 1_000)
        model.updateReflection(boundary + "a")
        XCTAssertEqual(model.reflectionLength, 2_001)
        XCTAssertEqual(model.reflection, boundary + "a", "超长文本应保留供用户自行修改")
        XCTAssertFalse(model.canSubmit)
        let tooLong = await model.submit()
        XCTAssertFalse(tooLong)
        XCTAssertTrue(harness.requests.isEmpty)
        model.updateReflection(boundary)
        XCTAssertEqual(model.reflectionLength, 2_000)
        XCTAssertTrue(model.canSubmit)
        let saved = await model.submit()
        XCTAssertTrue(saved)
        let body = try JSONDecoder().decode(CompletionBody.self, from: XCTUnwrap(script.postBodies.first))
        XCTAssertEqual(body.reflection, boundary)
    }

    func test409RefreshesTemplateAndNewPracticeUsesNewVersionAndKey() async throws {
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON(["code": "IDEMPOTENCY_CONFLICT", "message": "请求键内容或模板版本已改变，请重新开始"], status: 409),
            try speakingTasksJSON([speakingTaskJSON(version: 2)]),
            try speakingTasksJSON(speakingCompletionJSON(version: 2))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(), service: speakingTasksTestService(harness)) { _ in }
        model.updateReflection("旧版复盘")
        let saved = await model.submit()
        XCTAssertFalse(saved)
        XCTAssertEqual(model.task.version, 2)
        XCTAssertFalse(model.hasPendingCompletion)
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertTrue(model.canEdit)
        XCTAssertEqual(model.selfRating, 3)
        XCTAssertEqual(model.reflection, "")
        XCTAssertNotNil(model.notice)
        model.updateReflection("新版练习")
        let next = await model.submit()
        XCTAssertTrue(next)
        let bodies = try script.postBodies.map { try JSONDecoder().decode(CompletionBody.self, from: $0) }
        XCTAssertEqual(bodies.map(\.templateVersion), [1, 2])
        XCTAssertEqual(bodies.map(\.reflection), ["旧版复盘", "新版练习"])
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        let keys = posts.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertNotNil(keys[0])
        XCTAssertNotEqual(keys[0], keys[1])
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["POST", "GET", "POST"])
    }

    func testConflictRefreshFailurePreventsOldVersionSubmissionUntilRecovery() async throws {
        let script = SpeakingTasksResponseScript([
            MockHTTPResponse(statusCode: 409), MockHTTPResponse(statusCode: 503),
            try speakingTasksJSON([speakingTaskJSON(version: 2)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(), service: speakingTasksTestService(harness)) { _ in }
        let saved = await model.submit()
        XCTAssertFalse(saved)
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canSubmit)
        XCTAssertFalse(model.canEdit)
        XCTAssertTrue(model.canRefresh)
        XCTAssertNotNil(model.errorMessage)
        let forbidden = await model.submit()
        XCTAssertFalse(forbidden)
        XCTAssertEqual(harness.requests.count, 2)
        await model.refresh()
        XCTAssertEqual(model.task.version, 2)
        XCTAssertTrue(model.canEdit)
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertNil(model.errorMessage)
    }

    func testDefinitive4xxUnlocksPendingAnd404RequiresReload() async throws {
        for status in [400, 401, 403, 404, 422, 429] {
            let harness = try NetworkTestHarness { _ in
                try speakingTasksJSON(["code": "REJECTED", "message": "明确拒绝"], status: status)
            }
            let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(), service: speakingTasksTestService(harness)) { _ in
                XCTFail("被拒绝的请求不能合并为历史")
            }
            model.updateReflection("保留草稿")
            let saved = await model.submit()
            XCTAssertFalse(saved)
            XCTAssertFalse(model.hasPendingCompletion)
            XCTAssertFalse(model.isSubmitting)
            XCTAssertEqual(model.errorMessage, "明确拒绝")
            XCTAssertEqual(model.reflection, "保留草稿")
            XCTAssertEqual(model.requiresRefresh, status == 404)
            XCTAssertEqual(model.canEdit, status != 404)
        }
    }

    func testRefreshPreservesSameVersionDraftClearsChangedVersionAndHandlesRemovedTask() async throws {
        let script = SpeakingTasksResponseScript([
            try speakingTasksJSON([speakingTaskJSON()]),
            try speakingTasksJSON([speakingTaskJSON(version: 2)]),
            try speakingTasksJSON([] as [[String: Any]]),
            try speakingTasksJSON([speakingTaskJSON(version: 2)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SpeakingTaskDetailModel(task: try speakingTaskFixture(), service: speakingTasksTestService(harness)) { _ in }
        model.updateRating(4)
        model.updateReflection("草稿")
        await model.refresh()
        XCTAssertEqual(model.selfRating, 4)
        XCTAssertEqual(model.reflection, "草稿")
        await model.refresh()
        XCTAssertEqual(model.task.version, 2)
        XCTAssertEqual(model.selfRating, 3)
        XCTAssertEqual(model.reflection, "")
        XCTAssertNotNil(model.notice)
        await model.refresh()
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canSubmit)
        XCTAssertNotNil(model.errorMessage)
        await model.refresh()
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertTrue(model.canSubmit)
        XCTAssertNil(model.errorMessage)
    }
}

/// 单独解码请求正文，以精确比较字段类型和原文；不依赖 JSON 字典的输出顺序。
private struct CompletionBody: Decodable, Equatable {
    let templateVersion: Int
    let selfRating: Int
    let reflection: String
}

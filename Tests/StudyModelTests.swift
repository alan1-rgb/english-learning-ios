import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真正的 StudyService → APIClient → URLProtocol 链路测试，避免只测试手写服务替身。
@MainActor
final class StudyModelTests: XCTestCase {
    func testLoadQueueWordPreviewAndFlipWithoutNetwork() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        XCTAssertEqual(model.cards.map(\.wordId), ["101", "102"])
        XCTAssertEqual(model.word?.phonetic, "/wɜːd/")
        XCTAssertEqual(model.preview?.version, 7)
        XCTAssertEqual(model.preview?.intervalText(for: .good), "10 分钟后")
        XCTAssertEqual(model.totalCount, 2)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertFalse(model.isFlipped)
        XCTAssertFalse(model.canRate)
        XCTAssertFalse(model.isLoading)
        let requestCount = harness.requests.count
        model.flip()
        XCTAssertTrue(model.isFlipped)
        XCTAssertTrue(model.canRate)
        model.flip()
        XCTAssertFalse(model.isFlipped)
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, requestCount, "再次进入 Tab 不应丢弃当前队列")
    }

    func testRatingRequiresBackAndSendsPreviewVersionCamelCaseAndUUID() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        await model.rate(.good)
        XCTAssertTrue(server.reviewBodies.isEmpty, "未翻面不能提交")
        model.flip()
        await model.rate(.good)
        let request = try XCTUnwrap(harness.requests.first { $0.httpMethod == "POST" })
        XCTAssertEqual(request.url?.path, "/api/v1/reviews")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer study-test-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(server.reviewBodies.first)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["wordId", "expectedVersion", "rating"])
        XCTAssertEqual(json["wordId"] as? String, "101")
        XCTAssertEqual(json["expectedVersion"] as? Int, 7, "必须使用 preview.version，不是队列中的 3")
        XCTAssertEqual(json["rating"] as? String, "Good")
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.totalCount, 2)
        XCTAssertFalse(model.isFlipped, "下一张必须从正面开始")
        XCTAssertFalse(model.hasPendingReview)
    }

    func testAllFourRatingsUseDistinctUUIDsAndFinishAfterEmptyReload() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103", "104"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        for rating in StudyRating.allCases {
            model.flip()
            await model.rate(rating)
        }
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 4)
        XCTAssertEqual(Set(posts.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }).count, 4)
        let ratings = try server.reviewBodies.map {
            (try JSONSerialization.jsonObject(with: $0) as? [String: Any])?["rating"] as? String
        }
        XCTAssertEqual(ratings, ["Again", "Hard", "Good", "Easy"])
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 4)
        XCTAssertEqual(model.totalCount, 4)
        XCTAssertNil(model.currentCard)
        XCTAssertNil(model.preview)
        model.flip()
        XCTAssertFalse(model.isFlipped)
        await model.rate(.good)
        XCTAssertEqual(server.reviewBodies.count, 4)
    }

    func testEmptyQueueDoesNotRequestWordOrPreview() async throws {
        let server = try StudyMockServer(ids: [])
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.totalCount, 0)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testDisabledSchedulingStillLoadsWordAndAllowsFlipButNoRating() async throws {
        let server = try StudyMockServer(schedulingEnabled: false)
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.easy)
        XCTAssertNotNil(model.word)
        XCTAssertTrue(model.isFlipped)
        XCTAssertFalse(model.canRate)
        XCTAssertNil(model.preview)
        XCTAssertFalse(harness.requests.contains { $0.url?.path.hasSuffix("/preview") == true })
        XCTAssertTrue(server.reviewBodies.isEmpty)
    }

    func testDueScopeUsesDueEndpoint() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.load(scope: .due)
        XCTAssertEqual(model.scope, .due)
        XCTAssertEqual(model.currentCard?.wordId, "201")
        let request = try XCTUnwrap(harness.requests.first)
        XCTAssertEqual(request.url?.path, "/api/v1/study/due")
        XCTAssertEqual(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "limit", value: "100")])
    }

    func testFailedReviewRetriesSameBodyAndKeyWithoutAdvancingOrReloading() async throws {
        let server = try StudyMockServer()
        server.reviewResponses = [MockHTTPResponse(statusCode: 503)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.hard)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(model.hasPendingReview)
        XCTAssertTrue(model.isFlipped)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.canRate)
        let count = harness.requests.count
        await model.rate(.easy)
        await model.load(scope: .due)
        XCTAssertEqual(harness.requests.count, count, "待确认答案不能被新评分或刷新覆盖")
        await model.retryReview()
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[0].value(forHTTPHeaderField: "Idempotency-Key"), posts[1].value(forHTTPHeaderField: "Idempotency-Key"))
        // JSON 字段顺序不属于协议，所以按对象内容比较，而不要求字节序列一致。
        let bodies = try server.reviewBodies.map { try JSONSerialization.jsonObject(with: $0) as? NSDictionary }
        XCTAssertEqual(bodies[0], bodies[1])
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertNil(model.errorMessage)
    }

    func testInFlightReviewRejectsDoubleTapKeepsCardInteractiveAndCancellationCanRetry() async throws {
        let started = expectation(description: "评分请求已发送")
        started.assertForOverFulfill = false
        let server = try StudyMockServer()
        server.reviewResponses = [MockHTTPResponse(keepsConnectionOpen: true)]
        server.onReview = { started.fulfill() }
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        let task = Task { await model.rate(.good) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isSubmitting)
        XCTAssertFalse(model.isLoading, "不能用全屏加载态替换卡片")
        XCTAssertNotNil(model.word)
        await model.rate(.again)
        await model.retryReview()
        model.flip()
        XCTAssertFalse(model.isFlipped, "评分中仍允许翻看正反面")
        XCTAssertEqual(server.reviewBodies.count, 1)
        task.cancel()
        await task.value
        XCTAssertFalse(model.isSubmitting)
        XCTAssertTrue(model.hasPendingReview)
        await model.retryReview()
        XCTAssertEqual(model.completedCount, 1)
        let keys = harness.requests.filter { $0.httpMethod == "POST" }.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(keys[0], keys[1])
    }

    func testVersionConflictReloadsAndRequiresNewConfirmation() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101"]), try StudyMockServer.queue(["102"])]
        server.reviewResponses = [MockHTTPResponse(statusCode: 409, chunks: [Data(
            #"{"code":"CARD_VERSION_CONFLICT","message":"卡片已更新"}"#.utf8
        )])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.good)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertFalse(model.hasPendingReview)
        XCTAssertFalse(model.isFlipped)
        XCTAssertFalse(model.canRate)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(model.errorMessage?.contains("请重新确认") == true)
    }

    func testExhaustedBatchFetchesMoreBeforeCompletion() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101"]), try StudyMockServer.queue(["102"]), try StudyMockServer.queue([])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.good)
        XCTAssertFalse(model.isComplete)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.totalCount, 2)
        model.flip()
        await model.rate(.easy)
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 2)
    }

    func testMalformedQueueAndPreviewFailuresHaveRecoveryState() async throws {
        let server = try StudyMockServer()
        server.pages = [Data("not-json".utf8), try StudyMockServer.queue(["101"])]
        server.previewResponse = MockHTTPResponse(statusCode: 500)
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.isComplete)
        XCTAssertNotNil(model.errorMessage)
        await model.loadIfNeeded()
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertFalse(model.isPreparingCard)
        model.flip()
        XCTAssertFalse(model.canRate)
        XCTAssertNotNil(model.errorMessage)
    }

    func testHomeEntrySelectsScopeBeforeLoadingAndPreservesOngoingSession() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        model.open(scope: .due)
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.first?.url?.path, "/api/v1/study/due")
        model.flip()
        let count = harness.requests.count
        model.open(scope: .due)
        await model.loadIfNeeded()
        XCTAssertTrue(model.isFlipped)
        XCTAssertEqual(harness.requests.count, count)
    }

    func testSavedLastReviewIsNotResubmittedWhenNextQueueReadFails() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101"]), Data("bad-json".utf8), try StudyMockServer.queue([])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.good)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertFalse(model.hasPendingReview, "评分已确认，不应让用户再次提交")
        XCTAssertFalse(model.isComplete, "后续队列未知，不应提前展示完成态")
        XCTAssertNotNil(model.errorMessage)
        await model.loadMore()
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(server.reviewBodies.count, 1)
    }

    func testUnreadableSuccessResponseKeepsIdempotencyKeyForConfirmation() async throws {
        let server = try StudyMockServer()
        server.reviewResponses = [MockHTTPResponse(chunks: [Data("bad-json".utf8)])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.again)
        XCTAssertTrue(model.hasPendingReview, "HTTP 成功但正文损坏也可能已经计分")
        XCTAssertEqual(model.completedCount, 0)
        await model.retryReview()
        let keys = harness.requests.filter { $0.httpMethod == "POST" }.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(keys[0], keys[1])
        XCTAssertEqual(model.completedCount, 1)
    }

    func testOldSessionCannotSubmitOrFetchNextCard() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context), sessionContext: context)
        await model.loadIfNeeded()
        model.flip()
        context.advance()
        let count = harness.requests.count
        await model.rate(.easy)
        await model.load(scope: .due)
        await model.retryCard()
        XCTAssertEqual(harness.requests.count, count)
    }
}

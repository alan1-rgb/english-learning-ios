import Foundation
import XCTest
@testable import EnglishLearning

/// 经真实的 StudyService、APIClient 和 URLProtocol 验证拼写流程。
/// practice 只检查答案；只有正式提交得到可信回执后，完成数和当前卡片才允许变化。
@MainActor
final class SpellingModelTests: XCTestCase {
    func testModeSwitchResetsInteractionButPreservesQueueAndProgress() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.flip()
        await model.rate(.good)
        model.flip()
        let count = harness.requests.count

        model.changeMode(.spelling)
        assertInteractionReset(model)
        XCTAssertEqual(model.cards.map(\.wordId), ["102", "103"])
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.totalCount, 3)
        XCTAssertEqual(model.word?.id, "102")
        XCTAssertEqual(model.preview?.version, 7)
        model.updateAnswer("尚未判定的输入")
        model.flip()
        XCTAssertFalse(model.isFlipped, "拼写题面不能通过闪卡翻面显示英文")
        await model.rate(.easy)
        model.changeMode(.flashcard)
        assertInteractionReset(model)
        XCTAssertEqual(model.mode, .flashcard)
        XCTAssertFalse(model.canRate)
        XCTAssertEqual(harness.requests.count, count, "切模式只清交互，不重新获取队列或计分")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.lastCompletedCard?.word.id, "101", "模式切换应保留上一词的只读回看")
        model.open(scope: .due)
        XCTAssertNil(model.lastCompletedCard, "主动开启新范围时应清除上一轮回看")
    }

    func testSameScopeReloadKeepsOrderInputAndCompletedCount() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101", "102", "103"]),
                        try StudyMockServer.queue(["104", "103", "102"])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        await model.submitSpelling()
        model.updateAnswer("  未完成的答案  ")
        await model.load(scope: .all)

        XCTAssertEqual(model.cards.map(\.wordId), ["102", "103", "104"], "旧卡保持次序，新卡追加到末尾")
        XCTAssertEqual(model.answer, "  未完成的答案  ")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.totalCount, 4)
        XCTAssertEqual(model.mode, .spelling)
        XCTAssertEqual(model.preview?.version, 7)
        XCTAssertTrue(model.canEditAnswer)
        let count = harness.requests.count
        model.open(scope: .all)
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, count)
        XCTAssertEqual(model.answer, "  未完成的答案  ")
        XCTAssertEqual(model.lastCompletedCard?.word.id, "101", "同范围刷新不能清除已确认的上一词")
        await model.load(scope: .due)
        XCTAssertNil(model.lastCompletedCard, "直接加载另一个范围成功后也要清除上一轮回看")
        XCTAssertEqual(model.scope, .due)
    }

    func testSameCardWithNewPreviewVersionPreservesUncheckedInputAndFlip() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101", "102"])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("尚未检查的输入")
        // 普通刷新可以更新排期，但用户尚未检查的输入不应丢失；正式冲突恢复另有清理路径。
        server.previewVersion = 9
        await model.load(scope: .all)

        XCTAssertEqual(model.answer, "尚未检查的输入")
        XCTAssertNil(model.firstAnswer)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(model.preview?.version, 9)
        XCTAssertEqual(model.totalCount, 2)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(model.canEditAnswer)
        model.changeMode(.flashcard)
        model.flip()
        server.previewVersion = 10
        await model.load(scope: .all)
        XCTAssertTrue(model.isFlipped, "普通同范围刷新也保留闪卡翻面")
        XCTAssertEqual(model.preview?.version, 10)
        XCTAssertTrue(model.canRate)
    }

    func testFirstCorrectUsesPracticeThenFormalCamelCaseBodyAndPreviewVersion() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        let original = "  WORD-101\n"
        model.updateAnswer(original)
        await model.submitSpelling()
        XCTAssertTrue(server.spellingBodies.isEmpty, "尚未判定不能正式提交")
        await model.checkSpelling()

        let practice = try XCTUnwrap(harness.requests.first { $0.url?.path == "/api/v1/study/spelling/practice" })
        assertJSONPost(practice)
        XCTAssertNil(practice.value(forHTTPHeaderField: "Idempotency-Key"))
        let practiceBody = try object(XCTUnwrap(server.practiceBodies.first))
        XCTAssertEqual(Set(practiceBody.keys), ["wordId", "answer"])
        XCTAssertEqual(practiceBody["wordId"] as? String, "101")
        XCTAssertEqual(practiceBody["answer"] as? String, original)
        XCTAssertEqual(model.firstAnswer, original)
        XCTAssertEqual(model.spellingCheck?.correct, true)
        XCTAssertEqual(model.spellingCheck?.normalizedAnswer, "word-101")
        XCTAssertEqual(model.spellingRating, .good)
        XCTAssertEqual(model.spellingIntervalText, model.preview?.intervalText(for: .good))
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertTrue(server.spellingBodies.isEmpty)
        XCTAssertNil(model.lastCompletedCard, "practice 判对仍未保存成绩，不能生成上一词")
        XCTAssertTrue(model.canSubmitSpelling)
        XCTAssertFalse(model.canEditAnswer)
        XCTAssertFalse(model.canChangeMode)
        XCTAssertFalse(model.canReload)

        let count = harness.requests.count
        model.updateAnswer("不应覆盖首次答案")
        model.updateCorrection("首对不能纠错")
        model.changeMode(.flashcard)
        model.open(scope: .due)
        await model.load(scope: .all)
        await model.load(scope: .due)
        await model.retryCard()
        await model.checkSpelling()
        await model.checkCorrection()
        XCTAssertEqual(harness.requests.count, count)
        XCTAssertEqual(model.answer, original)
        XCTAssertEqual(model.correction, "")
        XCTAssertEqual(model.mode, .spelling)
        XCTAssertEqual(model.scope, .all)

        await model.submitSpelling()
        let formal = try XCTUnwrap(formalRequests(harness).first)
        assertJSONPost(formal)
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(formal.value(forHTTPHeaderField: "Idempotency-Key"))))
        let body = try object(XCTUnwrap(server.spellingBodies.first))
        XCTAssertEqual(Set(body.keys), ["wordId", "expectedVersion", "answer", "rating"])
        XCTAssertEqual(body["wordId"] as? String, "101")
        XCTAssertEqual(body["expectedVersion"] as? Int, 7, "必须取预览版本，队列版本是 3")
        XCTAssertEqual(body["answer"] as? String, original, "不能把 normalizedAnswer 当作首次原始答案")
        XCTAssertEqual(body["rating"] as? String, "Good")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.mode, .spelling)
        assertInteractionReset(model)
        XCTAssertFalse(model.hasPendingReview)
        XCTAssertTrue(server.reviewBodies.isEmpty, "拼写不得调用闪卡评分端点")
        let completed = try XCTUnwrap(model.lastCompletedCard)
        XCTAssertEqual(completed.word.id, "101")
        XCTAssertEqual(completed.word.word, "word-101")
        XCTAssertEqual(completed.result.wordId, "101")
        XCTAssertEqual(completed.result.rating, .good)
        XCTAssertEqual(completed.result.firstCorrect, true)
        // 正式回执是次日到期，应显示 1 天；不能误用预览里的 10 分钟或手机当前时间。
        XCTAssertEqual(completed.intervalText, "1 天后")
    }

    func testCorrectAnswerAllowsOnlyHardGoodEasyAndUsesDistinctSubmissionKeys() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        // 三档使用可区分的间隔，避免错误地固定显示 Good 时测试仍然通过。
        server.previewDueDates = [.hard: "2026-12-06T00:01:00Z", .easy: "2026-12-07T00:00:00Z"]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        XCTAssertEqual(model.shownSpellingRatings, [.hard, .good, .easy])

        for rating in [StudyRating.hard, .good, .easy] {
            let id = try XCTUnwrap(model.currentCard?.wordId)
            model.selectSpellingRating(.easy)
            XCTAssertEqual(model.spellingRating, .good, "判定前不能选择评级")
            model.updateAnswer("word-\(id)")
            await model.checkSpelling()
            model.selectSpellingRating(rating)
            model.selectSpellingRating(.again)
            XCTAssertEqual(model.spellingRating, rating, "首对不允许主动选择 Again")
            XCTAssertEqual(model.spellingIntervalText, model.preview?.intervalText(for: rating))
            await model.submitSpelling()
            XCTAssertEqual(model.spellingRating, .good, "下一张恢复默认 Good")
        }
        let ratings = try server.spellingBodies.map { try object($0)["rating"] as? String }
        XCTAssertEqual(ratings, ["Hard", "Good", "Easy"])
        let keys = try formalRequests(harness).map { request in
            try XCTUnwrap(UUID(uuidString: XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))))
        }
        XCTAssertEqual(Set(keys).count, 3, "不同词的正式提交应有各自的 UUID")
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 3)
    }

    func testFailedPracticeRetriesFrozenOriginalAcrossTransportAndInvalidResponses() async throws {
        // 除网络故障外，缺少字段或回包属于另一单词也不能算完成首次判定。
        let failures = [
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(chunks: [Data("bad-json".utf8)]),
            MockHTTPResponse(chunks: [Data(#"{"wordId":"101","correct":true}"#.utf8)]),
            MockHTTPResponse(chunks: [try StudyMockServer.practiceResult(wordId: "999")])
        ]
        for failure in failures {
            let server = try StudyMockServer()
            server.practiceResponses = [failure]
            let harness = try NetworkTestHarness(handler: server.handle)
            let model = makeModel(harness)
            await model.loadIfNeeded()
            model.changeMode(.spelling)
            model.updateAnswer("  WORD-101  ")
            await model.checkSpelling()
            XCTAssertNil(model.spellingCheck)
            XCTAssertNotNil(model.errorMessage)
            XCTAssertFalse(model.isCheckingSpelling)
            XCTAssertTrue(model.canCheckSpelling)
            XCTAssertFalse(model.canSubmitSpelling)
            XCTAssertFalse(model.canChangeMode)
            XCTAssertFalse(model.canReload)
            model.updateAnswer("word-102")
            model.changeMode(.flashcard)
            let count = harness.requests.count
            await model.load(scope: .due)
            await model.submitSpelling()
            XCTAssertEqual(harness.requests.count, count)
            await model.checkSpelling()

            XCTAssertEqual(server.practiceBodies.count, 2)
            XCTAssertEqual(try object(server.practiceBodies[0]) as NSDictionary,
                           try object(server.practiceBodies[1]) as NSDictionary)
            XCTAssertEqual(model.firstAnswer, "  WORD-101  ")
            XCTAssertEqual(model.spellingCheck?.correct, true)
            XCTAssertEqual(model.mode, .spelling)
            XCTAssertNil(model.errorMessage)
            XCTAssertEqual(model.completedCount, 0)
            XCTAssertTrue(server.spellingBodies.isEmpty)
        }
    }

    func testUnavailableCardDuringPracticeOrCorrectionReleasesLocksAndReloads() async throws {
        // 同一恢复规则覆盖首次判定和纠错；404/409 是明确拒绝，不应永久冻结旧答案。
        for (status, duringCorrection) in [(404, false), (409, false), (404, true), (409, true)] {
            let server = try StudyMockServer()
            server.pages = [try StudyMockServer.queue(["101"]), try StudyMockServer.queue(["102"])]
            let rejected = MockHTTPResponse(statusCode: status)
            server.practiceResponses = duringCorrection
                ? [MockHTTPResponse(chunks: [try StudyMockServer.practiceResult(correct: false)]), rejected]
                : [rejected]
            let harness = try NetworkTestHarness(handler: server.handle)
            let model = makeModel(harness)
            await model.loadIfNeeded()
            model.changeMode(.spelling)
            model.updateAnswer("wrong")
            await model.checkSpelling()
            if duringCorrection {
                model.updateCorrection("word-101")
                await model.checkCorrection()
            }
            assertInteractionReset(model)
            XCTAssertFalse(model.isCheckingSpelling)
            XCTAssertFalse(model.hasPendingReview)
            XCTAssertTrue(model.canReload)
            XCTAssertTrue(model.canChangeMode)
            XCTAssertTrue(model.canEditAnswer)
            XCTAssertEqual(model.currentCard?.wordId, "102")
            XCTAssertEqual(model.preview?.wordId, "102")
            XCTAssertEqual(model.completedCount, 0)
            XCTAssertNil(model.lastCompletedCard)
            XCTAssertNotNil(model.errorMessage)
            model.updateAnswer("word-102")
            await model.checkSpelling()
            XCTAssertEqual(model.spellingCheck?.correct, true, "恢复后必须可以为新卡重新作答")
            XCTAssertEqual(model.firstAnswer, "word-102")
            XCTAssertTrue(server.spellingBodies.isEmpty)
        }
    }

    func testPracticeBadRequestKeepsInputEditableForCorrectionAndRetry() async throws {
        let server = try StudyMockServer()
        server.practiceResponses = [MockHTTPResponse(statusCode: 400)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("被明确拒绝的输入")
        await model.checkSpelling()
        // 400 表示未进行有效判定，保留输入便于修改，但必须释放首次答案锁。
        XCTAssertEqual(model.answer, "被明确拒绝的输入")
        XCTAssertNil(model.firstAnswer)
        XCTAssertNil(model.spellingCheck)
        XCTAssertNotNil(model.preview)
        XCTAssertFalse(model.isCheckingSpelling)
        XCTAssertTrue(model.canEditAnswer)
        XCTAssertTrue(model.canReload)
        XCTAssertTrue(model.canChangeMode)
        XCTAssertNotNil(model.errorMessage)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        XCTAssertEqual(model.firstAnswer, "word-101")
        XCTAssertEqual(model.spellingCheck?.correct, true)
        XCTAssertEqual(try object(server.practiceBodies[0])["answer"] as? String, "被明确拒绝的输入")
        XCTAssertEqual(try object(server.practiceBodies[1])["answer"] as? String, "word-101")
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(server.spellingBodies.isEmpty)
    }

    func testCorrectionSuccessWrongAnswerAndFailureNeverChangeFirstWrongScore() async throws {
        let server = try StudyMockServer()
        // Again 故意设成 30 秒，确保纠错成功后仍显示首次答错的间隔，而非 Good 的 10 分钟。
        server.previewDueDates = [.again: "2026-12-06T00:00:30Z"]
        server.practiceResponses = [
            MockHTTPResponse(chunks: [try StudyMockServer.practiceResult(correct: false, normalizedAnswer: "wrong")]),
            MockHTTPResponse(chunks: [try StudyMockServer.practiceResult(correct: false, normalizedAnswer: "still wrong")]),
            MockHTTPResponse(statusCode: 503)
        ]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("  wrong  ")
        await model.checkSpelling()
        model.updateCorrection("still wrong")
        await model.checkCorrection()
        XCTAssertEqual(model.correctionCheck?.correct, false)
        model.updateCorrection("word-101")
        XCTAssertNil(model.correctionCheck, "修改纠错输入后旧判定必须消失")
        await model.checkCorrection()
        XCTAssertNil(model.correctionCheck)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(model.canCorrectSpelling)
        await model.checkCorrection()
        XCTAssertEqual(model.correctionCheck?.correct, true)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.spellingCheck?.correct, false)
        XCTAssertEqual(model.firstAnswer, "  wrong  ")
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertTrue(server.spellingBodies.isEmpty)
        model.selectSpellingRating(.easy)
        XCTAssertEqual(model.spellingRating, .good, "首错不能用三档按钮改变首次成绩")
        XCTAssertEqual(model.spellingIntervalText, model.preview?.intervalText(for: .again))
        let practiceAnswers = try server.practiceBodies.map { try object($0)["answer"] as? String }
        XCTAssertEqual(practiceAnswers, ["  wrong  ", "still wrong", "word-101", "word-101"])
        XCTAssertTrue(harness.requests.filter { $0.httpMethod == "POST" }.allSatisfy {
            $0.value(forHTTPHeaderField: "Idempotency-Key") == nil
        })

        await model.submitSpelling()
        let body = try object(XCTUnwrap(server.spellingBodies.first))
        XCTAssertEqual(body["answer"] as? String, "  wrong  ")
        XCTAssertEqual(body["rating"] as? String, "Again")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        assertInteractionReset(model)
    }

    func testInFlightPracticeRejectsDoubleTapAndCancellationKeepsFirstAnswer() async throws {
        let started = expectation(description: "首次判定已发送，等待取消")
        started.assertForOverFulfill = false
        let server = try StudyMockServer()
        server.practiceResponses = [MockHTTPResponse(keepsConnectionOpen: true)]
        server.onPractice = { started.fulfill() }
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        let task = Task { await model.checkSpelling() }
        // 不使用 sleep 猜测时序；服务端通知请求到达后，再检查请求过程中的互斥状态。
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isCheckingSpelling)
        XCTAssertFalse(model.canCheckSpelling)
        XCTAssertFalse(model.canChangeMode)
        XCTAssertFalse(model.canReload)
        model.updateAnswer("被阻止的修改")
        await model.checkSpelling()
        await model.submitSpelling()
        XCTAssertEqual(server.practiceBodies.count, 1)
        task.cancel()
        await task.value
        XCTAssertFalse(model.isCheckingSpelling)
        XCTAssertEqual(model.firstAnswer, "word-101")
        XCTAssertNil(model.spellingCheck)
        XCTAssertTrue(model.canCheckSpelling)
        await model.checkSpelling()
        XCTAssertEqual(model.spellingCheck?.correct, true)
        XCTAssertEqual(try object(server.practiceBodies[0]) as NSDictionary,
                       try object(server.practiceBodies[1]) as NSDictionary)
        XCTAssertTrue(server.spellingBodies.isEmpty)
    }

    func testInFlightFormalSubmitRejectsDoubleTapAndCancellationRetriesSameUUID() async throws {
        let started = expectation(description: "正式拼写请求已发送，等待取消")
        started.assertForOverFulfill = false
        let server = try StudyMockServer()
        server.spellingResponses = [MockHTTPResponse(keepsConnectionOpen: true)]
        server.onSpelling = { started.fulfill() }
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        let task = Task { await model.submitSpelling() }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isSubmitting)
        XCTAssertFalse(model.isLoading)
        XCTAssertNotNil(model.word)
        XCTAssertFalse(model.canSubmitSpelling)
        XCTAssertEqual(model.completedCount, 0)
        await model.submitSpelling()
        await model.retryReview()
        model.selectSpellingRating(.easy)
        XCTAssertEqual(server.spellingBodies.count, 1)
        task.cancel()
        await task.value
        XCTAssertFalse(model.isSubmitting)
        XCTAssertTrue(model.hasPendingReview)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        await model.retryReview()
        try assertSameFormalRetry(server, harness)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertFalse(model.hasPendingReview)
    }

    func testFailedFormalSubmitFreezesAnswerRatingAndVersionUntilRetry() async throws {
        let server = try StudyMockServer()
        server.spellingResponses = [MockHTTPResponse(statusCode: 503)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer(" WORD-101 ")
        await model.checkSpelling()
        model.selectSpellingRating(.hard)
        await model.submitSpelling()
        XCTAssertTrue(model.hasPendingReview)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertNotNil(model.errorMessage)
        let count = harness.requests.count
        model.selectSpellingRating(.easy)
        model.updateAnswer("different")
        model.changeMode(.flashcard)
        await model.load(scope: .due)
        await model.submitSpelling()
        XCTAssertEqual(harness.requests.count, count)
        XCTAssertEqual(model.spellingRating, .hard)
        await model.retryReview()
        try assertSameFormalRetry(server, harness)
        let body = try object(server.spellingBodies[1])
        XCTAssertEqual(body["rating"] as? String, "Hard")
        XCTAssertEqual(body["answer"] as? String, " WORD-101 ")
        XCTAssertEqual(body["expectedVersion"] as? Int, 7)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertNil(model.errorMessage)
    }

    func testMalformedOrContradictoryFormalSuccessMustBeConfirmedByRetry() async throws {
        // HTTP 200 不足以证明这次成绩已经确认；每个变体只破坏一个关键字段。
        let valid = try object(StudyMockServer.reviewResult(firstCorrect: true))
        var damaged: [Data] = [Data("bad-json".utf8)]
        let overrides: [(String, Any)] = [
            ("firstCorrect", NSNull()), ("firstCorrect", false), ("firstCorrect", "true"),
            ("wordId", "999"), ("rating", "Easy"), ("version", 7)
        ]
        for (field, value) in overrides {
            var body = valid
            body[field] = value
            damaged.append(try JSONSerialization.data(withJSONObject: body))
        }
        var missing = valid
        missing.removeValue(forKey: "firstCorrect")
        damaged.append(try JSONSerialization.data(withJSONObject: missing))

        for data in damaged {
            let server = try StudyMockServer()
            server.spellingResponses = [MockHTTPResponse(chunks: [data])]
            let harness = try NetworkTestHarness(handler: server.handle)
            let model = makeModel(harness)
            await model.loadIfNeeded()
            model.changeMode(.spelling)
            model.updateAnswer("word-101")
            await model.checkSpelling()
            await model.submitSpelling()
            XCTAssertTrue(model.hasPendingReview)
            XCTAssertEqual(model.completedCount, 0)
            XCTAssertEqual(model.currentCard?.wordId, "101")
            XCTAssertEqual(model.firstAnswer, "word-101")
            XCTAssertNotNil(model.errorMessage)
            XCTAssertNil(model.lastCompletedCard, "损坏或矛盾回执不能创建已完成记录")
            await model.retryReview()
            try assertSameFormalRetry(server, harness)
            XCTAssertEqual(model.completedCount, 1)
            XCTAssertEqual(model.lastCompletedCard?.word.id, "101")
            XCTAssertEqual(model.lastCompletedCard?.intervalText, "1 天后")
            XCTAssertFalse(model.hasPendingReview)
        }
    }

    func testFirstWrongCannotAcceptFormalResponseClaimingFirstCorrect() async throws {
        let server = try StudyMockServer()
        server.spellingResponses = [MockHTTPResponse(chunks: [
            try StudyMockServer.reviewResult(rating: .again, firstCorrect: true)
        ])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("")
        await model.checkSpelling()
        XCTAssertEqual(model.spellingCheck?.correct, false, "空答案合法，由服务端判错")
        XCTAssertTrue(model.canSubmitSpelling, "纠错是练习，不是正式提交的前置条件")
        await model.submitSpelling()
        XCTAssertTrue(model.hasPendingReview)
        XCTAssertEqual(model.completedCount, 0)
        await model.retryReview()
        try assertSameFormalRetry(server, harness)
        XCTAssertEqual(model.completedCount, 1)
    }

    func testExpiredSessionDiscardsPracticeAndFormalResultsAndBlocksFurtherRequests() async throws {
        // 在请求到达服务器之后切换会话，模拟退出登录时旧请求的成功响应才返回。
        for expiresDuringPractice in [true, false] {
            let context = SessionContext()
            let server = try StudyMockServer()
            let harness = try NetworkTestHarness(handler: server.handle)
            let model = makeModel(harness, context: context)
            await model.loadIfNeeded()
            model.changeMode(.spelling)
            model.updateAnswer("word-101")
            if expiresDuringPractice { server.onPractice = { context.advance() } }
            await model.checkSpelling()
            if expiresDuringPractice {
                XCTAssertNil(model.spellingCheck)
            } else {
                server.onSpelling = { context.advance() }
                await model.submitSpelling()
                XCTAssertTrue(model.hasPendingReview, "旧会话的回执不能确认本地成绩")
            }
            XCTAssertEqual(model.completedCount, 0)
            XCTAssertEqual(model.currentCard?.wordId, "101")
            XCTAssertFalse(model.isCheckingSpelling)
            XCTAssertFalse(model.isSubmitting)
            XCTAssertFalse(model.canChangeMode)
            let count = harness.requests.count
            await model.checkSpelling()
            await model.checkCorrection()
            await model.submitSpelling()
            await model.retryReview()
            await model.load(scope: .due)
            await model.retryCard()
            await model.loadMore()
            XCTAssertEqual(harness.requests.count, count, "失效会话不能再发送学习请求")
        }
    }

    func testConflictOrMissingCardClearsFirstAnswerAndReloadsPreview() async throws {
        for status in [409, 404] {
            let server = try StudyMockServer()
            server.pages = [try StudyMockServer.queue(["101", "102"]), try StudyMockServer.queue(["101", "102"])]
            server.spellingResponses = [MockHTTPResponse(statusCode: status, chunks: [Data(
                #"{"code":"CARD_VERSION_CONFLICT","message":"卡片已更新"}"#.utf8
            )])]
            let harness = try NetworkTestHarness(handler: server.handle)
            let model = makeModel(harness)
            await model.loadIfNeeded()
            model.changeMode(.spelling)
            model.updateAnswer("wrong")
            await model.checkSpelling()
            model.updateCorrection("word-101")
            await model.checkCorrection()
            server.previewVersion = 9
            await model.submitSpelling()

            assertInteractionReset(model)
            XCTAssertFalse(model.hasPendingReview)
            XCTAssertEqual(model.completedCount, 0)
            XCTAssertEqual(model.currentCard?.wordId, "101")
            XCTAssertEqual(model.preview?.version, 9)
            XCTAssertTrue(model.canEditAnswer)
            XCTAssertFalse(model.canSubmitSpelling)
            XCTAssertNotNil(model.errorMessage)
            let count = server.spellingBodies.count
            await model.retryReview()
            await model.submitSpelling()
            XCTAssertEqual(server.spellingBodies.count, count)
            model.updateAnswer("word-101")
            await model.checkSpelling()
            await model.submitSpelling()
            XCTAssertEqual(try object(server.spellingBodies[1])["expectedVersion"] as? Int, 9)
            let keys = formalRequests(harness).map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
            XCTAssertNotEqual(keys[0], keys[1], "重新确认新版本是新提交，必须更换 UUID")
            XCTAssertEqual(model.completedCount, 1)
        }
    }

    func testConflictRefreshFailureLeavesNoStaleAnswerOrPreviewAndCanRecover() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101", "102"]), Data("bad-json".utf8),
                        try StudyMockServer.queue(["101", "102"])]
        server.spellingResponses = [MockHTTPResponse(statusCode: 409)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        await model.submitSpelling()
        assertInteractionReset(model)
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.hasPendingReview)
        XCTAssertFalse(model.canCheckSpelling)
        XCTAssertFalse(model.canSubmitSpelling)
        XCTAssertTrue(model.canReload)
        XCTAssertTrue(model.errorMessage?.contains("加载失败") == true, "刷新失败不能显示刷新成功提示")
        server.previewVersion = 10
        await model.load(scope: .all)
        XCTAssertEqual(model.preview?.version, 10)
        XCTAssertTrue(model.canEditAnswer)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.completedCount, 0)
    }

    func testBadRequestReleasesFirstAnswerButRequiresFreshPreview() async throws {
        let server = try StudyMockServer()
        server.spellingResponses = [MockHTTPResponse(statusCode: 400)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("wrong")
        await model.checkSpelling()
        model.updateCorrection("word-101")
        await model.checkCorrection()
        await model.submitSpelling()
        assertInteractionReset(model)
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.hasPendingReview)
        XCTAssertTrue(model.canReload)
        XCTAssertFalse(model.canCheckSpelling)
        XCTAssertFalse(model.canSubmitSpelling)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.completedCount, 0)
        let count = harness.requests.count
        await model.retryReview()
        await model.submitSpelling()
        XCTAssertEqual(harness.requests.count, count)
        server.previewVersion = 11
        await model.retryCard()
        XCTAssertEqual(model.preview?.version, 11)
        XCTAssertTrue(model.canEditAnswer)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        await model.submitSpelling()
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(try object(server.spellingBodies[1])["expectedVersion"] as? Int, 11)
        let keys = formalRequests(harness).map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertNotEqual(keys[0], keys[1])
    }

    func testExhaustedBatchRetriesQueueOnlyThenFinishesAfterConfirmedEmptyQueue() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101"]), Data("bad-json".utf8),
                        try StudyMockServer.queue(["102"]), try StudyMockServer.queue([])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        await model.submitSpelling()
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertFalse(model.hasPendingReview, "评分已保存，后续读取失败不能要求再次评分")
        XCTAssertFalse(model.isComplete)
        XCTAssertNil(model.currentCard)
        XCTAssertNotNil(model.errorMessage)
        assertInteractionReset(model)
        await model.retryReview()
        await model.loadMore()
        XCTAssertEqual(server.spellingBodies.count, 1)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.totalCount, 2)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertFalse(model.isComplete)
        XCTAssertNil(model.errorMessage)
        model.updateAnswer("word-102")
        await model.checkSpelling()
        await model.submitSpelling()
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 2)
        XCTAssertEqual(model.totalCount, 2)
        XCTAssertNil(model.word)
        XCTAssertNil(model.preview)
        let count = harness.requests.count
        await model.submitSpelling()
        await model.checkSpelling()
        await model.loadMore()
        XCTAssertEqual(harness.requests.count, count)
        XCTAssertEqual(server.spellingBodies.count, 2)
        XCTAssertEqual(model.lastCompletedCard?.word.id, "102", "最近成功的词应替换上一条记录")
        XCTAssertEqual(model.lastCompletedCard?.intervalText, "1 天后")
        model.open(scope: .all)
        XCTAssertNil(model.lastCompletedCard, "学完后重新开始同一范围，也属于新一轮")
    }

    func testPromptCleansEscapedLineBreaksAndFallsBackToDefinition() async throws {
        // 字典可能存的是两个字符的反斜杠+n，而不是实际换行；空译文必须继续尝试 definition。
        let cases: [(String?, String?, String?)] = [
            ("  第一行\\r\\n第二行\\n第三行\\r第四行\\t词义  ", "unused", "第一行\n第二行\n第三行\n第四行 词义"),
            ("  实际换行\n下一行  ", "unused", "实际换行\n下一行"),
            (" \\n\\t ", "  English\\ndefinition  ", "English\ndefinition"),
            (nil, "  fallback  ", "fallback"),
            (" ", nil, nil),
            (nil, "\\n\\t", nil)
        ]
        for (translation, definition, expected) in cases {
            let server = try StudyMockServer()
            var word: [String: Any] = ["id": "101", "word": "word-101"]
            word["translation"] = translation
            word["definition"] = definition
            server.wordResponse = MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: word)])
            let harness = try NetworkTestHarness(handler: server.handle)
            let model = makeModel(harness)
            await model.loadIfNeeded()
            model.changeMode(.spelling)
            XCTAssertEqual(model.spellingPrompt, expected)
            XCTAssertEqual(model.canCheckSpelling, expected != nil, "没有题面时不能盲目提交首次答案")
            if expected == nil {
                await model.checkSpelling()
                XCTAssertTrue(server.practiceBodies.isEmpty)
            }
        }
    }

    func testAnswerAndCorrectionLimitsUseUTF16AndPermitEmptyAnswer() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        // 非 BMP 字符占两个 UTF-16 单元，用它区分 Swift 字符数与后端 Java 的长度规则。
        let pair = "\u{1F600}"
        model.updateAnswer(String(repeating: pair, count: 128))
        XCTAssertFalse(model.canCheckSpelling)
        await model.checkSpelling()
        XCTAssertNil(model.firstAnswer, "被长度校验挡住时不能冻结答案")
        XCTAssertTrue(server.practiceBodies.isEmpty)
        model.updateAnswer(String(repeating: pair, count: 127) + "a")
        XCTAssertTrue(model.canCheckSpelling, "255 个 UTF-16 单元允许提交")
        model.updateAnswer("")
        XCTAssertTrue(model.canCheckSpelling)
        await model.checkSpelling()
        XCTAssertEqual(model.firstAnswer, "")
        XCTAssertEqual(model.spellingCheck?.correct, false)
        model.updateCorrection(String(repeating: pair, count: 128))
        XCTAssertFalse(model.canCorrectSpelling)
        await model.checkCorrection()
        XCTAssertEqual(server.practiceBodies.count, 1)
        model.updateCorrection(String(repeating: pair, count: 127) + "a")
        XCTAssertTrue(model.canCorrectSpelling)
        XCTAssertTrue(model.canSubmitSpelling, "纠错输入不能阻止提交首次成绩")
    }

    func testDisabledSchedulingAllowsPromptButBlocksSpellingRequests() async throws {
        let server = try StudyMockServer(schedulingEnabled: false)
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        XCTAssertNotNil(model.spellingPrompt)
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.canEditAnswer)
        XCTAssertFalse(model.canCheckSpelling)
        XCTAssertFalse(model.canSubmitSpelling)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        await model.submitSpelling()
        XCTAssertTrue(server.practiceBodies.isEmpty)
        XCTAssertTrue(server.spellingBodies.isEmpty)
        XCTAssertFalse(harness.requests.contains { $0.url?.path.hasSuffix("/preview") == true })
    }

    // 自动页面流程与上面的手动接口分别测试：自动跳词不能改变 practice / 正式保存的网络协议。
    func testAutomaticCorrectAnswerSavesGoodAndAdvancesWithOriginalAnswer() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        let original = "  WORD-101\n"
        model.updateAnswer(original)
        await model.checkSpellingAndAdvance()

        XCTAssertEqual(server.practiceBodies.count, 1)
        XCTAssertEqual(server.spellingBodies.count, 1)
        let body = try object(XCTUnwrap(server.spellingBodies.first))
        XCTAssertEqual(body["answer"] as? String, original)
        XCTAssertEqual(body["rating"] as? String, "Good")
        XCTAssertEqual(body["expectedVersion"] as? Int, 7)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.lastCompletedCard?.result.firstCorrect, true)
        XCTAssertTrue(server.reviewBodies.isEmpty)
        assertInteractionReset(model)
    }

    func testAutomaticWrongAnswerWaitsForRatingAndCorrectionStillSavesAgain() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("wrong")
        await model.checkSpellingAndAdvance()
        XCTAssertEqual(model.spellingCheck?.correct, false)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertTrue(server.spellingBodies.isEmpty, "首错先展示正确拼写，让用户主动确认 Again")

        model.updateCorrection("word-101")
        await model.checkCorrection()
        XCTAssertEqual(model.correctionCheck?.correct, true)
        await model.checkSpellingAndAdvance()
        XCTAssertTrue(server.spellingBodies.isEmpty, "纠错正确不能触发首答正确的自动跳词")
        model.clearSpellingDraftOnLeave(cardID: "101")
        XCTAssertEqual(model.correction, "")
        XCTAssertNil(model.correctionCheck)
        XCTAssertEqual(model.firstAnswer, "wrong")
        XCTAssertEqual(model.spellingCheck?.correct, false)
        await model.submitSpelling()
        let body = try object(XCTUnwrap(server.spellingBodies.first))
        XCTAssertEqual(body["rating"] as? String, "Again")
        XCTAssertEqual(body["answer"] as? String, "wrong")
        XCTAssertEqual(model.completedCount, 1)
    }

    func testAutomaticPracticeFailureKeepsFrozenAnswerAcrossLeavingAndRetries() async throws {
        let server = try StudyMockServer()
        server.practiceResponses = [MockHTTPResponse(statusCode: 503)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer(" WORD-101 ")
        await model.checkSpellingAndAdvance()
        XCTAssertNil(model.spellingCheck)
        XCTAssertTrue(server.spellingBodies.isEmpty)
        model.clearSpellingDraftOnLeave(cardID: "101")
        model.updateAnswer("other")
        XCTAssertEqual(model.firstAnswer, " WORD-101 ")
        XCTAssertEqual(model.answer, " WORD-101 ")
        XCTAssertTrue(model.canCheckSpelling)
        await model.checkSpellingAndAdvance()

        XCTAssertEqual(server.practiceBodies.count, 2)
        XCTAssertEqual(try object(server.practiceBodies[0]) as NSDictionary,
                       try object(server.practiceBodies[1]) as NSDictionary)
        XCTAssertEqual(server.spellingBodies.count, 1)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.currentCard?.wordId, "102")
    }

    func testAutomaticFormalFailureAndLeavingPreservePendingUUIDAndGrade() async throws {
        let server = try StudyMockServer()
        server.spellingResponses = [MockHTTPResponse(statusCode: 503)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        await model.checkSpellingAndAdvance()
        XCTAssertTrue(model.hasPendingReview)
        XCTAssertEqual(model.completedCount, 0)
        model.clearSpellingDraftOnLeave(cardID: "101")
        XCTAssertEqual(model.firstAnswer, "word-101")
        XCTAssertEqual(model.spellingCheck?.correct, true)
        XCTAssertEqual(model.spellingRating, .good)
        XCTAssertFalse(model.canEditAnswer)
        await model.checkSpellingAndAdvance()
        XCTAssertEqual(server.practiceBodies.count, 1)
        XCTAssertEqual(server.spellingBodies.count, 1)
        await model.retryReview()

        try assertSameFormalRetry(server, harness)
        XCTAssertFalse(model.hasPendingReview)
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.currentCard?.wordId, "102")
    }

    func testLeavingClearsOnlyUnfrozenDraftAndKeepsQueue() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        // 很长的粘贴内容必须原样保留到显式离开；长度校验只阻止请求，不截断输入。
        let original = String(repeating: "long-word ", count: 30)
        model.updateAnswer(original)
        XCTAssertEqual(model.answer, original)
        XCTAssertFalse(model.canCheckSpelling)
        let count = harness.requests.count
        model.clearSpellingDraftOnLeave(cardID: "101")
        XCTAssertEqual(model.answer, "")
        XCTAssertNil(model.firstAnswer)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(model.cards.count, 2)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertNotNil(model.preview)
        XCTAssertEqual(harness.requests.count, count, "离开不会请求队列或产生评分")
        XCTAssertTrue(model.canEditAnswer)
    }

    func testAutomaticInFlightPracticeIgnoresDoubleTapAndLeaveKeepsFrozenAnswer() async throws {
        let started = expectation(description: "自动流程首次判定已经发出")
        started.assertForOverFulfill = false
        let server = try StudyMockServer()
        server.practiceResponses = [MockHTTPResponse(keepsConnectionOpen: true)]
        server.onPractice = { started.fulfill() }
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        let task = Task { await model.checkSpellingAndAdvance() }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 2)
        model.clearSpellingDraftOnLeave(cardID: "101")
        await model.checkSpellingAndAdvance()
        XCTAssertEqual(server.practiceBodies.count, 1)
        XCTAssertEqual(model.firstAnswer, "word-101")
        XCTAssertTrue(server.spellingBodies.isEmpty)
        task.cancel()
        await task.value
        XCTAssertTrue(model.canCheckSpelling)
        XCTAssertEqual(model.completedCount, 0)
        await model.checkSpellingAndAdvance()
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(server.spellingBodies.count, 1)
    }

    func testAutomaticPracticeConflictDoesNotSubmitReplacementCard() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101"]), try StudyMockServer.queue(["102"])]
        server.practiceResponses = [MockHTTPResponse(statusCode: 409)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        await model.checkSpellingAndAdvance()
        // 冲突会更换卡片；自动包装器必须结束旧动作，不能把原答案提交给替换后的词。
        XCTAssertEqual(model.currentCard?.wordId, "102")
        assertInteractionReset(model)
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(server.spellingBodies.isEmpty)
        XCTAssertTrue(model.canEditAnswer)
    }

    func testSpellingNavigationClearsDraftWithoutScoringAndOldViewCannotClearNewDraft() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = makeModel(harness)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("unfinished")
        XCTAssertTrue(model.canNavigate)
        XCTAssertTrue(model.canGoNext)
        await model.navigate(.next)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.answer, "")
        model.updateAnswer("new draft")
        // 模拟旧卡 0.3 秒退出动画结束后才触发 onDisappear，新卡输入不能被旧视图清理。
        model.clearSpellingDraftOnLeave(cardID: "101")
        XCTAssertEqual(model.answer, "new draft")
        XCTAssertTrue(model.canGoPrevious)
        await model.navigate(.previous)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(model.answer, "")
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(server.spellingBodies.isEmpty)
        XCTAssertTrue(server.practiceBodies.isEmpty)
        model.updateAnswer("wrong")
        await model.checkSpellingAndAdvance()
        XCTAssertFalse(model.canNavigate, "首次判定后必须先保存成绩，不能通过切词丢弃冻结答案")
        await model.navigate(.next)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(model.firstAnswer, "wrong")
    }

    // 以下辅助方法仅合并重复的准备与断言；每个测试仍显式调用要验证的公开 API。
    private func makeModel(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> StudyModel {
        StudyModel(service: studyTestService(harness, context: context), sessionContext: context)
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func formalRequests(_ harness: NetworkTestHarness) -> [URLRequest] {
        harness.requests.filter { $0.url?.path == "/api/v1/study/spelling" }
    }

    private func assertJSONPost(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(request.httpMethod, "POST", file: file, line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer study-test-token", file: file, line: line)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json", file: file, line: line)
    }

    private func assertInteractionReset(_ model: StudyModel, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(model.isFlipped, file: file, line: line)
        XCTAssertEqual(model.answer, "", file: file, line: line)
        XCTAssertNil(model.firstAnswer, file: file, line: line)
        XCTAssertNil(model.spellingCheck, file: file, line: line)
        XCTAssertEqual(model.correction, "", file: file, line: line)
        XCTAssertNil(model.correctionCheck, file: file, line: line)
        XCTAssertEqual(model.spellingRating, .good, file: file, line: line)
    }

    private func assertSameFormalRetry(_ server: StudyMockServer, _ harness: NetworkTestHarness,
                                       file: StaticString = #filePath, line: UInt = #line) throws {
        let requests = formalRequests(harness)
        XCTAssertEqual(requests.count, 2, file: file, line: line)
        let first = try XCTUnwrap(requests.first, file: file, line: line)
        let last = try XCTUnwrap(requests.last, file: file, line: line)
        let key = try XCTUnwrap(first.value(forHTTPHeaderField: "Idempotency-Key"), file: file, line: line)
        XCTAssertNotNil(UUID(uuidString: key), file: file, line: line)
        XCTAssertEqual(last.value(forHTTPHeaderField: "Idempotency-Key"), key, file: file, line: line)
        // JSON 对象字段顺序不固定，因此比较解析后的对象，不能比较原始字节顺序。
        XCTAssertEqual(server.spellingBodies.count, 2, file: file, line: line)
        XCTAssertEqual(try object(XCTUnwrap(server.spellingBodies.first)) as NSDictionary,
                       try object(XCTUnwrap(server.spellingBodies.last)) as NSDictionary, file: file, line: line)
    }
}

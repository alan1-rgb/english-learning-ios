import Foundation
import XCTest
@testable import EnglishLearning

/// 所有详情测试通过真实服务加载题目；模型只收集答案，判分及首答身份始终以服务器响应为准。
@MainActor
final class GrammarDetailModelTests: XCTestCase {
    func testInitialLoadFailureRetriesAndLoadedPointDoesNotLoadAgain() async throws {
        let script = GrammarResponseScript([
            MockHTTPResponse(statusCode: 503), try grammarJSON(grammarPoint()), MockHTTPResponse(statusCode: 500)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        XCTAssertFalse(model.canEdit)
        await model.loadIfNeeded()
        XCTAssertNil(model.point)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.canRefresh)
        await model.loadIfNeeded()
        XCTAssertEqual(model.point?.id, "42")
        XCTAssertTrue(model.canEdit)
        XCTAssertNil(model.errorMessage)
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, 2)
        model.updateAnswer("draft", exerciseId: "101")
        await model.refresh()
        XCTAssertEqual(model.point?.id, "42")
        XCTAssertEqual(model.answers["101"], "draft")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.count, 3)
    }

    func testSuccessUsesServerResultAndUpdatesHistoryWithoutInferringFirstAttempt() async throws {
        // 历史、题目和详情逐层准备，让每个数组字面量都有确定的元素类型。
        let history: [[String: Any]] = [grammarAttempt("300")]
        let exercises: [[String: Any]] = [grammarExercise(history: history)]
        let point: [String: Any] = grammarPoint(exercises: exercises)
        let responses: [MockHTTPResponse] = [
            try grammarJSON(point),
            try grammarJSON(grammarAttempt("301", answer: "GOES", correct: false, first: false), status: 201)
        ]
        let script = GrammarResponseScript(responses)
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.updateAnswer("GOES", exerciseId: "101")
        let saved = await model.submit(exerciseId: "101")
        XCTAssertTrue(saved)
        let result = try XCTUnwrap(model.results["101"])
        XCTAssertEqual(result.id, "301")
        XCTAssertEqual(result.answer, "GOES")
        XCTAssertFalse(result.correct, "客户端不能按自己对答案的理解覆盖服务端判分")
        XCTAssertFalse(result.firstAttempt)
        XCTAssertEqual(result.expectedAnswer, "goes")
        XCTAssertEqual(result.explanation, "第三人称单数使用 goes。")
        XCTAssertEqual(model.point?.exercises.first?.history.map(\.id), ["301", "300"])
        XCTAssertNil(model.pendingExerciseId)
        XCTAssertNil(model.submittingId)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.canEdit)
        XCTAssertTrue(model.canRefresh)
        XCTAssertEqual(script.postBodies, [["answer": "GOES"]])
        let noPending = await model.retryPending()
        XCTAssertFalse(noPending)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testSeparateConfirmedSubmissionsUseFreshUUIDEvenForSameAnswer() async throws {
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint()), try grammarJSON(grammarAttempt()),
            try grammarJSON(grammarAttempt("302", first: false))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.updateAnswer("goes", exerciseId: "101")
        let first = await model.submit(exerciseId: "101")
        let second = await model.submit(exerciseId: "101")
        XCTAssertTrue(first)
        XCTAssertTrue(second)
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2)
        let keys = try posts.map { request in
            try XCTUnwrap(UUID(uuidString: XCTUnwrap(request.value(forHTTPHeaderField: "Idempotency-Key"))))
        }
        XCTAssertEqual(Set(keys).count, 2, "用户明确开始另一轮作答时必须创建新幂等键")
        XCTAssertEqual(script.postBodies, [["answer": "goes"], ["answer": "goes"]])
        XCTAssertEqual(model.point?.exercises.first?.history.map(\.id), ["302", "301"])
        XCTAssertEqual(model.results["101"]?.firstAttempt, false)
    }

    func testUncertainNetworkFailureLocksOriginalAnswerAndRetriesOriginalKeyAndVersion() async throws {
        let original = "  goes\n"
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint(exercises: [grammarExercise(version: 7), grammarExercise("102")])),
            MockHTTPResponse(error: URLError(.networkConnectionLost)),
            try grammarJSON(grammarAttempt(version: 7, answer: original))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.updateAnswer(original, exerciseId: "101")
        model.updateAnswer("another", exerciseId: "102")
        let saved = await model.submit(exerciseId: "101")
        XCTAssertFalse(saved)
        XCTAssertEqual(harness.requests.count, 2, "网络层不能自行重复提交 POST")
        XCTAssertEqual(model.pendingExerciseId, "101")
        XCTAssertNil(model.submittingId)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.canEdit)
        XCTAssertFalse(model.canRefresh)
        model.updateAnswer("changed", exerciseId: "101")
        await model.refresh()
        let duplicate = await model.submit(exerciseId: "101")
        let other = await model.submit(exerciseId: "102")
        XCTAssertFalse(duplicate)
        XCTAssertFalse(other)
        XCTAssertEqual(model.answers["101"], original)
        XCTAssertEqual(harness.requests.count, 2)
        let confirmed = await model.retryPending()
        XCTAssertTrue(confirmed)
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2)
        let key = try XCTUnwrap(posts.first?.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertNotNil(UUID(uuidString: key))
        XCTAssertEqual(posts.last?.value(forHTTPHeaderField: "Idempotency-Key"), key)
        XCTAssertEqual(posts.map { $0.value(forHTTPHeaderField: "X-Exercise-Version") }, ["7", "7"])
        XCTAssertEqual(script.postBodies, [["answer": original], ["answer": original]])
        XCTAssertNil(model.pendingExerciseId)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.canEdit)
        XCTAssertEqual(model.results["101"]?.answer, original)
    }

    func testMalformedSuccessAndServerFailureKeepPendingUntilSameKeyIsConfirmed() async throws {
        // 已经收到响应也不一定能确定是否记分：500 或损坏的成功 JSON 都不能换键重交。
        for failure in [MockHTTPResponse(statusCode: 500), MockHTTPResponse(chunks: [Data("{".utf8)])] {
            let script = GrammarResponseScript([
                try grammarJSON(grammarPoint()), failure, try grammarJSON(grammarAttempt())
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
            await model.refresh()
            model.updateAnswer("goes", exerciseId: "101")
            let failed = await model.submit(exerciseId: "101")
            XCTAssertFalse(failed)
            XCTAssertEqual(model.pendingExerciseId, "101")
            XCTAssertFalse(model.canEdit)
            XCTAssertTrue(model.results.isEmpty)
            let recovered = await model.retryPending()
            XCTAssertTrue(recovered)
            let posts = harness.requests.filter { $0.httpMethod == "POST" }
            XCTAssertEqual(posts.count, 2)
            let key = try XCTUnwrap(posts.first?.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertEqual(posts.last?.value(forHTTPHeaderField: "Idempotency-Key"), key)
            XCTAssertEqual(script.postBodies, [["answer": "goes"], ["answer": "goes"]])
            XCTAssertNil(model.pendingExerciseId)
        }
    }

    func testInFlightSubmissionBlocksDuplicateOtherExerciseRefreshAndEditingThenCancellationCanRetry() async throws {
        let started = expectation(description: "第一次 POST 已经到达并保持连接")
        let stopped = expectation(description: "取消任务已经关闭挂起的连接")
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint(exercises: [grammarExercise(), grammarExercise("102")])),
            MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() }),
            try grammarJSON(grammarAttempt())
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.updateAnswer("goes", exerciseId: "101")
        model.updateAnswer("other", exerciseId: "102")
        let submission = Task { await model.submit(exerciseId: "101") }
        defer { submission.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(model.submittingId, "101")
        XCTAssertEqual(model.pendingExerciseId, "101")
        XCTAssertFalse(model.canEdit)
        XCTAssertFalse(model.canRefresh)
        model.updateAnswer("changed", exerciseId: "101")
        let duplicate = await model.submit(exerciseId: "101")
        let another = await model.submit(exerciseId: "102")
        let prematureRetry = await model.retryPending()
        await model.refresh()
        XCTAssertFalse(duplicate)
        XCTAssertFalse(another)
        XCTAssertFalse(prematureRetry)
        XCTAssertEqual(model.answers["101"], "goes")
        XCTAssertEqual(harness.requests.count, 2)
        submission.cancel()
        let cancelledResult = await submission.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(cancelledResult)
        XCTAssertNil(model.submittingId)
        XCTAssertEqual(model.pendingExerciseId, "101", "取消连接不代表服务器没有记分，仍需确认原请求")
        XCTAssertFalse(model.canEdit)
        let confirmed = await model.retryPending()
        XCTAssertTrue(confirmed)
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2)
        let key = try XCTUnwrap(posts.first?.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertEqual(posts.last?.value(forHTTPHeaderField: "Idempotency-Key"), key)
        XCTAssertEqual(script.postBodies, [["answer": "goes"], ["answer": "goes"]])
        XCTAssertTrue(model.canEdit)
    }

    func test409AutomaticallyLoadsNewVersionClearsDraftAndUsesFreshKeyForNewAnswer() async throws {
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint()), MockHTTPResponse(statusCode: 409),
            try grammarJSON(grammarPoint(exercises: [grammarExercise(version: 2)])),
            try grammarJSON(grammarAttempt(version: 2, answer: "new answer"))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.updateAnswer("old answer", exerciseId: "101")
        let oldSaved = await model.submit(exerciseId: "101")
        XCTAssertFalse(oldSaved)
        XCTAssertEqual(model.point?.exercises.first?.version, 2)
        XCTAssertTrue(model.answers.isEmpty)
        XCTAssertTrue(model.selectedTokens.isEmpty)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertNil(model.pendingExerciseId)
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertTrue(model.canEdit)
        XCTAssertFalse(model.canSubmit("101"))
        XCTAssertNotNil(model.notice)
        XCTAssertNil(model.errorMessage)
        let pendingRetry = await model.retryPending()
        XCTAssertFalse(pendingRetry)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "POST", "GET"])
        model.updateAnswer("new answer", exerciseId: "101")
        let newSaved = await model.submit(exerciseId: "101")
        XCTAssertTrue(newSaved)
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.map { $0.value(forHTTPHeaderField: "X-Exercise-Version") }, ["1", "2"])
        let oldKey = try XCTUnwrap(posts.first?.value(forHTTPHeaderField: "Idempotency-Key"))
        let newKey = try XCTUnwrap(posts.last?.value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertNotEqual(oldKey, newKey)
        XCTAssertNotNil(UUID(uuidString: newKey))
        XCTAssertEqual(script.postBodies, [["answer": "old answer"], ["answer": "new answer"]])
        XCTAssertNil(model.notice)
    }

    func test409ClearsExistingResultsAndTokenSelectionsAcrossAllExercises() async throws {
        // 把响应里的历史、题目数组与详情分开，降低嵌套字典和数组的类型推断负担。
        let initialExercises: [[String: Any]] = [
            grammarExercise(type: "ORDER", options: ["I", "go"]), grammarExercise("102")
        ]
        let initial: [String: Any] = grammarPoint(exercises: initialExercises)
        let confirmedAttempt: [String: Any] = grammarAttempt(answer: "I go")
        let history: [[String: Any]] = [confirmedAttempt]
        let refreshedExercises: [[String: Any]] = [
            grammarExercise(type: "ORDER", options: ["I", "go"], history: history),
            grammarExercise("102", version: 2)
        ]
        let refreshed: [String: Any] = grammarPoint(exercises: refreshedExercises)
        let responses: [MockHTTPResponse] = [
            try grammarJSON(initial), try grammarJSON(confirmedAttempt),
            MockHTTPResponse(statusCode: 409), try grammarJSON(refreshed)
        ]
        let script = GrammarResponseScript(responses)
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.appendToken(at: 0, exerciseId: "101")
        model.appendToken(at: 1, exerciseId: "101")
        let firstSaved = await model.submit(exerciseId: "101")
        XCTAssertTrue(firstSaved)
        XCTAssertEqual(model.results["101"]?.id, "301")
        XCTAssertEqual(model.selectedTokens["101"], [0, 1])
        model.updateAnswer("old answer", exerciseId: "102")
        let conflicted = await model.submit(exerciseId: "102")
        XCTAssertFalse(conflicted)
        // 冲突前明确存在草稿、选词和评分，再检查清空，避免对空字典作没有意义的断言。
        XCTAssertTrue(model.answers.isEmpty)
        XCTAssertTrue(model.selectedTokens.isEmpty)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertNil(model.pendingExerciseId)
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertTrue(model.canEdit)
        XCTAssertEqual(model.point?.exercises.last?.version, 2)
        XCTAssertEqual(model.point?.exercises.first?.history.first?.id, "301",
                       "清除本地结果面板不应删除服务器返回的正式历史")
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "POST", "POST", "GET"])
    }

    func test409FailedReloadBlocksOldExerciseUntilLoadIfNeededRecovers() async throws {
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint()), MockHTTPResponse(statusCode: 409), MockHTTPResponse(statusCode: 503),
            try grammarJSON(grammarPoint(exercises: [grammarExercise(version: 2)]))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.updateAnswer("old", exerciseId: "101")
        let saved = await model.submit(exerciseId: "101")
        XCTAssertFalse(saved)
        XCTAssertEqual(model.point?.exercises.first?.version, 1, "加载失败可以保留显示，但绝不能再提交旧题")
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertTrue(model.answers.isEmpty)
        XCTAssertNil(model.pendingExerciseId)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNotNil(model.notice)
        XCTAssertFalse(model.canEdit)
        XCTAssertTrue(model.canRefresh)
        model.updateAnswer("unsafe", exerciseId: "101")
        XCTAssertTrue(model.answers.isEmpty)
        XCTAssertFalse(model.canSubmit("101"))
        let oldSubmit = await model.submit(exerciseId: "101")
        let oldRetry = await model.retryPending()
        XCTAssertFalse(oldSubmit)
        XCTAssertFalse(oldRetry)
        XCTAssertEqual(harness.requests.count, 3)
        await model.loadIfNeeded()
        XCTAssertEqual(model.point?.exercises.first?.version, 2)
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertTrue(model.canEdit)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "POST", "GET", "GET"])
    }

    func test409CancelledReloadStillRequiresFreshQuestionOnReentry() async throws {
        let started = expectation(description: "409 后的刷新连接挂起")
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint()), MockHTTPResponse(statusCode: 409),
            MockHTTPResponse(keepsConnectionOpen: true),
            try grammarJSON(grammarPoint(exercises: [grammarExercise(version: 2)]))
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.updateAnswer("old", exerciseId: "101")
        let submission = Task { await model.submit(exerciseId: "101") }
        defer { submission.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoading)
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canEdit)
        submission.cancel()
        let result = await submission.value
        XCTAssertFalse(result)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.submittingId)
        XCTAssertTrue(model.requiresRefresh)
        XCTAssertFalse(model.canEdit)
        await model.loadIfNeeded()
        XCTAssertEqual(model.point?.exercises.first?.version, 2)
        XCTAssertFalse(model.requiresRefresh)
        XCTAssertTrue(model.canEdit)
        XCTAssertEqual(harness.requests.count, 4)
    }

    func test400And404ClearPendingPreserveDraftAndAllowCorrectedAnswerWithNewKey() async throws {
        for status in [400, 404] {
            let script = GrammarResponseScript([
                try grammarJSON(grammarPoint()),
                try grammarJSON(["code": "INVALID_ANSWER", "message": "请检查输入"], status: status),
                try grammarJSON(grammarAttempt(answer: "corrected"))
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
            await model.refresh()
            model.updateAnswer("invalid", exerciseId: "101")
            let failed = await model.submit(exerciseId: "101")
            XCTAssertFalse(failed)
            XCTAssertEqual(model.errorMessage, "请检查输入")
            XCTAssertEqual(model.answers["101"], "invalid")
            XCTAssertTrue(model.results.isEmpty)
            XCTAssertNil(model.pendingExerciseId)
            XCTAssertNil(model.submittingId)
            XCTAssertFalse(model.requiresRefresh)
            XCTAssertTrue(model.canEdit)
            let noPending = await model.retryPending()
            XCTAssertFalse(noPending)
            model.updateAnswer("corrected", exerciseId: "101")
            let saved = await model.submit(exerciseId: "101")
            XCTAssertTrue(saved)
            XCTAssertNil(model.errorMessage)
            let posts = harness.requests.filter { $0.httpMethod == "POST" }
            XCTAssertEqual(posts.count, 2)
            let oldKey = try XCTUnwrap(posts.first?.value(forHTTPHeaderField: "Idempotency-Key"))
            let newKey = try XCTUnwrap(posts.last?.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertNotEqual(oldKey, newKey)
            XCTAssertEqual(script.postBodies, [["answer": "invalid"], ["answer": "corrected"]])
        }
    }

    func testOrderTokensUseIndicesAndOnlyExplicitResetClearsSelection() async throws {
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint(exercises: [
                grammarExercise(type: "ORDER", options: ["had", "had", "I"]), grammarExercise("102")
            ])), try grammarJSON(grammarAttempt(answer: "I had had"))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        for index in [2, 0, 1, 0, -1, 3] { model.appendToken(at: index, exerciseId: "101") }
        XCTAssertEqual(model.selectedTokens["101"], [2, 0, 1])
        XCTAssertEqual(model.answers["101"], "I had had")
        model.appendToken(at: 0, exerciseId: "102")
        model.appendToken(at: 0, exerciseId: "999")
        XCTAssertNil(model.answers["102"])
        XCTAssertNil(model.answers["999"])
        let saved = await model.submit(exerciseId: "101")
        XCTAssertTrue(saved)
        XCTAssertEqual(script.postBodies, [["answer": "I had had"]])
        // 手工输入保留已选索引；重复点同一词块不能覆盖刚编辑的答案，行为与 Web 一致。
        model.updateAnswer("manual correction", exerciseId: "101")
        XCTAssertEqual(model.selectedTokens["101"], [2, 0, 1])
        model.appendToken(at: 1, exerciseId: "101")
        XCTAssertEqual(model.answers["101"], "manual correction")
        model.resetOrder(exerciseId: "101")
        XCTAssertEqual(model.selectedTokens["101"], [])
        XCTAssertEqual(model.answers["101"], "")
        XCTAssertFalse(model.canSubmit("101"))
        model.appendToken(at: 1, exerciseId: "101")
        XCTAssertEqual(model.selectedTokens["101"], [1])
        XCTAssertEqual(model.answers["101"], "had")
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testOrderManualEditThenAppendMatchesWebAndUsesSameSubmitEndpoint() async throws {
        let manual = "  We go home.\n"
        let script = GrammarResponseScript([
            try grammarJSON(grammarPoint(exercises: [grammarExercise(type: "ORDER", options: ["I", "go", "home"])])),
            try grammarJSON(grammarAttempt(answer: manual)),
            try grammarJSON(grammarAttempt("302", answer: "I go", first: false))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.appendToken(at: 0, exerciseId: "101")
        model.updateAnswer(manual, exerciseId: "101")
        XCTAssertEqual(model.selectedTokens["101"], [0])
        let manualSaved = await model.submit(exerciseId: "101")
        XCTAssertTrue(manualSaved)
        // 与 Web appendWord 一样，下一次点选从原索引序列重建答案，不拼到手工文本末尾。
        model.appendToken(at: 1, exerciseId: "101")
        XCTAssertEqual(model.selectedTokens["101"], [0, 1])
        XCTAssertEqual(model.answers["101"], "I go")
        let orderedSaved = await model.submit(exerciseId: "101")
        XCTAssertTrue(orderedSaved)
        XCTAssertEqual(script.postBodies, [["answer": manual], ["answer": "I go"]],
                       "手输与词块答案走同一提交方法，空白保留原样，不额外提交词块索引")
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.map { $0.url?.path }, Array(repeating: "/api/v1/grammar-exercises/101/attempts", count: 2))
        // 手工删空也不等于清空词块；只有 resetOrder 才开始一轮全新的点击顺序。
        model.updateAnswer("", exerciseId: "101")
        XCTAssertEqual(model.selectedTokens["101"], [0, 1])
        XCTAssertFalse(model.canSubmit("101"))
        model.appendToken(at: 2, exerciseId: "101")
        XCTAssertEqual(model.answers["101"], "I go home")
    }

    func testBlankUnknownChoiceAndUTF16LengthValidationPreventInvalidPosts() async throws {
        let script = GrammarResponseScript([try grammarJSON(grammarPoint(exercises: [
            grammarExercise(), grammarExercise("102", type: "CHOICE", options: ["go", "goes"])
        ]))])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        for invalid in ["", " \n\t", String(repeating: "a", count: 1_001), String(repeating: "𠮷", count: 501)] {
            model.updateAnswer(invalid, exerciseId: "101")
            XCTAssertFalse(model.canSubmit("101"))
            let saved = await model.submit(exerciseId: "101")
            XCTAssertFalse(saved)
        }
        // 汉字与补充字符的 UTF-8/UTF-16 长度不同，边界应按生产约定而不是可见字符数计算。
        for valid in ["goes", String(repeating: "a", count: 1_000), String(repeating: "𠮷", count: 500)] {
            model.updateAnswer(valid, exerciseId: "101")
            XCTAssertTrue(model.canSubmit("101"))
        }
        for invalid in ["GOES", " goes ", "other"] {
            model.updateAnswer(invalid, exerciseId: "102")
            XCTAssertFalse(model.canSubmit("102"))
            let saved = await model.submit(exerciseId: "102")
            XCTAssertFalse(saved)
        }
        model.updateAnswer("goes", exerciseId: "102")
        XCTAssertTrue(model.canSubmit("102"))
        model.updateAnswer("answer", exerciseId: "999")
        XCTAssertFalse(model.canSubmit("999"))
        let unknown = await model.submit(exerciseId: "999")
        XCTAssertFalse(unknown)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testRefreshPreservesSameVersionDraftTokensAndResultButClearsChangedOrRemovedExercises() async throws {
        // 三次详情响应分别构造，编译器无需在响应数组里一次推断所有嵌套 JSON。
        let initialExercises: [[String: Any]] = [
            grammarExercise(type: "ORDER", options: ["I", "go"]), grammarExercise("102")
        ]
        let initial: [String: Any] = grammarPoint(exercises: initialExercises)
        let confirmedAttempt: [String: Any] = grammarAttempt(answer: "I go")
        // 同版本的服务器历史也包含刚确认的提交，让保留草稿的场景保持数据一致。
        let history: [[String: Any]] = [confirmedAttempt]
        let sameVersionExercises: [[String: Any]] = [
            grammarExercise(type: "ORDER", options: ["I", "go"], history: history), grammarExercise("102")
        ]
        let sameVersion: [String: Any] = grammarPoint(exercises: sameVersionExercises)
        let changedExercises: [[String: Any]] = [
            grammarExercise(type: "ORDER", version: 2, options: ["I", "went"])
        ]
        let changed: [String: Any] = grammarPoint(exercises: changedExercises)
        let responses: [MockHTTPResponse] = [
            try grammarJSON(initial), try grammarJSON(confirmedAttempt),
            try grammarJSON(sameVersion), try grammarJSON(changed)
        ]
        let script = GrammarResponseScript(responses)
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        model.appendToken(at: 0, exerciseId: "101")
        model.appendToken(at: 1, exerciseId: "101")
        model.updateAnswer("removed draft", exerciseId: "102")
        let saved = await model.submit(exerciseId: "101")
        XCTAssertTrue(saved)
        await model.refresh()
        XCTAssertEqual(model.answers["101"], "I go")
        XCTAssertEqual(model.answers["102"], "removed draft")
        XCTAssertEqual(model.selectedTokens["101"], [0, 1])
        XCTAssertEqual(model.results["101"]?.id, "301")
        await model.refresh()
        XCTAssertEqual(model.point?.exercises.map(\.id), ["101"])
        XCTAssertEqual(model.point?.exercises.first?.version, 2)
        XCTAssertTrue(model.answers.isEmpty)
        XCTAssertTrue(model.selectedTokens.isEmpty)
        XCTAssertTrue(model.results.isEmpty)
        XCTAssertTrue(model.canEdit)
        XCTAssertFalse(model.canSubmit("101"))
        XCTAssertEqual(harness.requests.count, 4)
    }

    func testLoadAndIdempotentReplayKeepOnlyNewestTwentyUniqueHistoryWithServerVersionFlags() async throws {
        // 把历史生成拆成有明确类型的小步骤，避免编译器在 map 中同时推断多种重载和 JSON 字典。
        // 仍生成 ID 1...25，版本在 13 处分界，且仅 8、14 保留服务器首答标记。
        var history: [[String: Any]] = []
        for id in 1...25 {
            let attemptId: String = String(id)
            let version: Int = id < 13 ? 1 : 2
            let firstAttempt: Bool = id == 8 || id == 14
            let attempt: [String: Any] = grammarAttempt(attemptId, version: version, first: firstAttempt)
            history.append(attempt)
        }
        // 每层 JSON 单独构造；重复历史的顺序和随后两次提交的响应内容保持不变。
        let duplicatedHistory: [[String: Any]] = history + history
        let exercise: [String: Any] = grammarExercise(version: 2, history: duplicatedHistory)
        let exercises: [[String: Any]] = [exercise]
        let point: [String: Any] = grammarPoint(exercises: exercises)
        let replay: [String: Any] = grammarAttempt("25", version: 2, answer: "confirmed", first: false)
        let nextAttempt: [String: Any] = grammarAttempt("26", version: 2, answer: "confirmed", first: false)
        let responses: [MockHTTPResponse] = [
            try grammarJSON(point), try grammarJSON(replay), try grammarJSON(nextAttempt)
        ]
        let script = GrammarResponseScript(responses)
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = GrammarDetailModel(pointId: "42", service: grammarTestService(harness))
        await model.refresh()
        // 保留原可选链：加载失败时仍比较 nil，不把原有相等断言改成提前抛错。
        let loadedHistory: [GrammarAttempt]? = model.point?.exercises.first?.history
        let loadedIDs: [String]? = loadedHistory?.map(\GrammarAttempt.id)
        let expectedLoadedIDs: [String] = (6...25).reversed().map { (id: Int) -> String in String(id) }
        XCTAssertEqual(loadedIDs, expectedLoadedIDs)
        model.updateAnswer("confirmed", exerciseId: "101")
        let replayed = await model.submit(exerciseId: "101")
        XCTAssertTrue(replayed)
        var recent: [GrammarAttempt] = try XCTUnwrap(model.point?.exercises.first?.history)
        XCTAssertEqual(recent.count, 20)
        XCTAssertEqual(recent.filter { $0.id == "25" }.count, 1)
        XCTAssertEqual(recent.first?.answer, "confirmed", "幂等响应应更新同 ID 记录而不是追加重复行")
        let next = await model.submit(exerciseId: "101")
        XCTAssertTrue(next)
        recent = try XCTUnwrap(model.point?.exercises.first?.history)
        // 排序预期仍是 26 到 7；拆开筛选和取 ID，并明确 key path 的根类型。
        let recentIDs: [String] = recent.map(\GrammarAttempt.id)
        let expectedRecentIDs: [String] = (7...26).reversed().map { (id: Int) -> String in String(id) }
        let firstAttempts: [GrammarAttempt] = recent.filter(\GrammarAttempt.firstAttempt)
        let firstAttemptIDs: [String] = firstAttempts.map(\GrammarAttempt.id)
        XCTAssertEqual(recentIDs, expectedRecentIDs)
        XCTAssertEqual(firstAttemptIDs, ["14", "8"])
        XCTAssertEqual(recent.first(where: { $0.id == "8" })?.exerciseVersion, 1)
        XCTAssertEqual(recent.first(where: { $0.id == "14" })?.exerciseVersion, 2)
        XCTAssertEqual(harness.requests.count, 3)
    }
}

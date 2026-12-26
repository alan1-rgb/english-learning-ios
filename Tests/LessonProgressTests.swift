import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class LessonProgressSaverTests: XCTestCase {
    func testWindowCoalescesChangesAndFlushSavesLatestOnly() async {
        var saved: [LessonProgress] = []
        let saver = LessonProgressSaver(delayNanoseconds: 60_000_000_000) { saved.append($0) }
        saver.schedule(progress(100))
        saver.schedule(progress(200))
        saver.schedule(progress(300))
        XCTAssertTrue(saved.isEmpty, "节流窗口内只更新内存，不发出请求")
        await saver.flush()
        XCTAssertEqual(saved.map(\.positionMs), [300])
        await saver.flush()
        XCTAssertEqual(saved.count, 1, "相同快照不重复保存")
    }

    func testTimerEventuallySavesWithoutWaitingForPlaybackToStop() async {
        let written = expectation(description: "节流窗口主动保存")
        var saved: [LessonProgress] = []
        let saver = LessonProgressSaver(delayNanoseconds: 0) {
            saved.append($0)
            written.fulfill()
        }
        saver.schedule(progress(100))
        saver.schedule(progress(200))
        await fulfillment(of: [written], timeout: 2)
        XCTAssertEqual(saved.map(\.positionMs), [200])
    }

    func testExitFlushWaitsForOldWriteAndSendsLatestAfterIt() async {
        let started = expectation(description: "第一笔保存开始")
        var continuation: CheckedContinuation<Void, Never>?
        var saved: [LessonProgress] = []
        let saver = LessonProgressSaver(delayNanoseconds: 60_000_000_000) { value in
            saved.append(value)
            if saved.count == 1 {
                await withCheckedContinuation {
                    continuation = $0
                    started.fulfill()
                }
            }
        }
        saver.schedule(progress(100))
        let first = Task { await saver.flush() }
        await fulfillment(of: [started], timeout: 2)
        saver.schedule(progress(200))
        saver.schedule(progress(300))
        let exit = Task { await saver.flush() }
        XCTAssertEqual(saved.map(\.positionMs), [100])
        continuation?.resume()
        await first.value
        await exit.value
        XCTAssertEqual(saved.map(\.positionMs), [100, 300], "旧请求结束后才允许最新位置发送")
    }

    func testTransientFailureRetriesLatestOnNextFlush() async {
        var attempts: [LessonProgress] = []
        let saver = LessonProgressSaver(delayNanoseconds: 60_000_000_000) {
            attempts.append($0)
            if attempts.count == 1 { throw URLError(.notConnectedToInternet) }
        }
        saver.schedule(progress(100))
        await saver.flush()
        saver.schedule(progress(200))
        await saver.flush()
        XCTAssertEqual(attempts.map(\.positionMs), [100, 200])
    }

    func testVersionConflictStopsOldWritesUntilNewContentIsPrepared() async {
        var attempts: [LessonProgress] = []
        let saver = LessonProgressSaver(delayNanoseconds: 60_000_000_000) {
            attempts.append($0)
            if attempts.count == 1 {
                throw APIError.http(statusCode: 409, code: "CONTENT_VERSION_CONFLICT", message: nil)
            }
        }
        saver.schedule(progress(100))
        await saver.flush()
        saver.schedule(progress(200))
        await saver.flush()
        XCTAssertEqual(attempts.count, 1)
        saver.prepare(contentVersion: 2)
        saver.schedule(LessonProgress(contentVersion: 2, sentenceIndex: 0, positionMs: 0, completed: false))
        await saver.flush()
        XCTAssertEqual(attempts.map(\.contentVersion), [1, 2])
    }

    func testTwoPageInstancesShareQueueForSameLesson() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 204) }
        let service = lessonsTestService(harness)
        let oldPage = service.progressSaver(lessonId: "10")
        let newPage = service.progressSaver(lessonId: "10")
        XCTAssertTrue(oldPage === newPage)
        XCTAssertFalse(oldPage === service.progressSaver(lessonId: "11"))
        oldPage.schedule(progress(100))
        newPage.schedule(progress(200))
        await oldPage.flush()
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testCompletionWaitsForOlderWriteAndReportsFailures() async {
        let entered = expectation(description: "旧位置保存已开始")
        var continuation: CheckedContinuation<Void, Never>?
        var snapshots: [LessonProgress] = []
        let saver = LessonProgressSaver(delayNanoseconds: 60_000_000_000) { value in
            snapshots.append(value)
            if snapshots.count == 1 {
                await withCheckedContinuation {
                    continuation = $0
                    entered.fulfill()
                }
            }
        }
        saver.schedule(progress(150))
        let oldWrite = Task { await saver.flush() }
        await fulfillment(of: [entered], timeout: 2)
        // 相同位置仅修改 completed，也必须排在旧请求之后写入。
        saver.schedule(LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: 150, completed: true))
        let completion = Task { await saver.flushCompletion() }
        continuation?.resume()
        let oldResult = await oldWrite.value
        let completionResult = await completion.value
        XCTAssertTrue(oldResult)
        XCTAssertTrue(completionResult)
        XCTAssertEqual(snapshots.map(\.completed), [false, true])

        var attempts = 0
        let failing = LessonProgressSaver { _ in
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
        }
        failing.schedule(progress(150))
        let failed = await failing.flush()
        let retried = await failing.flush()
        XCTAssertFalse(failed, "手动完成必须知道保存失败，不能只根据 flush 返回就显示成功")
        XCTAssertTrue(retried)
    }

    func testManualCompletionFinishesWhilePlaybackKeepsSchedulingNewPositions() async {
        var snapshots: [LessonProgress] = []
        var saver: LessonProgressSaver!
        var playbackContinues = true
        saver = LessonProgressSaver(delayNanoseconds: 60_000_000_000) { progress in
            snapshots.append(progress)
            if playbackContinues {
                // 模拟每次 PUT 期间都有新 tick：手动完成不能为了追赶位置一直立即发请求。
                saver.schedule(LessonProgress(contentVersion: 1, sentenceIndex: 0,
                                              positionMs: progress.positionMs + 250, completed: true))
            }
        }
        saver.schedule(LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: 100, completed: true))
        let completed = await saver.flushCompletion()
        XCTAssertTrue(completed)
        XCTAssertEqual(snapshots.map(\.positionMs), [100], "完成确认不等待播放停止，也不绕过后续节流")
        playbackContinues = false
        await saver.flush()
        XCTAssertEqual(snapshots.map(\.positionMs), [100, 350], "新位置仍保留在原保存队列")
        // 断开测试闭包与 saver 的引用环，避免这个可控夹具残留到后续测试。
        saver = nil
    }

    func testCompletionWritesThePositionCapturedAtTheTapEvenWhenStatusWasAlreadySaved() async {
        var snapshots: [LessonProgress] = []
        let saver = LessonProgressSaver(delayNanoseconds: 60_000_000_000) { snapshots.append($0) }
        let earlier = LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: 100, completed: true)
        let atTap = LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: 350, completed: true)
        saver.schedule(earlier)
        let firstConfirmed = await saver.flushCompletion()
        XCTAssertTrue(firstConfirmed)
        saver.schedule(atTap)
        let tapConfirmed = await saver.flushCompletion()
        XCTAssertTrue(tapConfirmed)
        XCTAssertEqual(snapshots, [earlier, atTap], "只要按下按钮时的位置没有保存，就必须把那一刻的快照送到服务器")
    }

    func testCompletionConflictReportsFailureUntilVersionRefresh() async {
        let saver = LessonProgressSaver { _ in
            throw APIError.http(statusCode: 409, code: "CONTENT_VERSION_CONFLICT", message: nil)
        }
        saver.schedule(progress(150))
        let first = await saver.flush()
        let retry = await saver.flush()
        XCTAssertFalse(first)
        XCTAssertFalse(retry, "409 停写后没有发请求，不能误报为已保存")
    }

    private func progress(_ position: Int) -> LessonProgress {
        LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: position, completed: false)
    }
}

@MainActor
final class LessonModelTests: XCTestCase {
    func testReadingWithoutMediaRestoresSelectsAndSavesOnExit() async throws {
        let saved = expectation(description: "退出保存")
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(readingFixture.utf8)])
            case "/api/v1/lessons/10/media":
                return MockHTTPResponse(statusCode: 204)
            case "/api/v1/me/lessons/10/progress":
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(body["contentVersion"] as? Int, 2)
                XCTAssertEqual(body["sentenceIndex"] as? Int, 0)
                XCTAssertEqual(body["positionMs"] as? Int, 150)
                XCTAssertEqual(body["completed"] as? Bool, false)
                saved.fulfill()
                return MockHTTPResponse(statusCode: 204)
            default:
                XCTFail("不应下载不存在的音频")
                return MockHTTPResponse(statusCode: 500)
            }
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        await model.activate()
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.positionMs, 150)
        XCTAssertNil(model.media)
        XCTAssertFalse(model.isLoadingAudio)
        XCTAssertFalse(model.audio.isReady)
        model.selectSentence(0)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertFalse(model.isActive)
        XCTAssertFalse(model.audio.isPlaying)
    }

    func testManualCompletionPersistsWithoutMediaAndRestoresOnReentry() async throws {
        var stored: LessonProgress?
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/progress") == true {
                stored = try JSONDecoder().decode(LessonProgress.self, from: requestBodyData(request))
                return MockHTTPResponse(statusCode: 204)
            }
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(readingFixture.utf8)) as? [String: Any])
            if let progress = stored {
                json["progress"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(progress))
            }
            return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        await model.activate()
        await model.markCompleted()
        XCTAssertTrue(model.completed)
        XCTAssertFalse(model.isSavingCompletion)
        XCTAssertNil(model.completionErrorMessage)
        XCTAssertEqual(stored, LessonProgress(contentVersion: 2, sentenceIndex: 1, positionMs: 150, completed: true))
        // 已完成后再换句、离页仍必须携带 true，不能被自动保存退回未完成。
        model.selectSentence(0)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertEqual(stored?.completed, true)
        let reentered = LessonModel(lessonId: "10", service: service)
        await reentered.activate()
        XCTAssertTrue(reentered.completed)
        XCTAssertEqual(reentered.currentSentenceIndex, 0)
        let writes = harness.requests.filter { $0.httpMethod == "PUT" }.count
        await reentered.markCompleted()
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "PUT" }.count, writes, "已完成不重复提交")
        reentered.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    func testManualCompletionFailureKeepsRetryAndConflictCanReload() async throws {
        for status in [500, 409] {
            var attempts = 0
            var version = 2
            let harness = try NetworkTestHarness { request in
                if request.url?.path.hasSuffix("/progress") == true {
                    attempts += 1
                    return MockHTTPResponse(statusCode: attempts == 1 ? status : 204)
                }
                if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(readingFixture.utf8)) as? [String: Any])
                json["version"] = version
                return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
            }
            let service = lessonsTestService(harness)
            let model = LessonModel(lessonId: "10", service: service)
            await model.activate()
            await model.markCompleted()
            XCTAssertTrue(model.completed, "保留用户完成意图，失败由错误状态单独呈现")
            XCTAssertNotNil(model.completionErrorMessage)
            XCTAssertFalse(model.isSavingCompletion)
            if status == 409 {
                await model.markCompleted()
                XCTAssertEqual(attempts, 1, "版本冲突时重试按钮不能继续上传旧正文索引")
                XCTAssertNotNil(model.completionErrorMessage)
                version = 3
                await model.retry()
                XCTAssertFalse(model.completed, "新正文不能继承旧版本的完成标记")
            }
            await model.markCompleted()
            XCTAssertTrue(model.completed)
            XCTAssertNil(model.completionErrorMessage)
            XCTAssertEqual(attempts, 2)
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
        }
    }

    func testEmptyLessonNeverSavesInvalidSentenceZero() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            XCTAssertEqual(request.httpMethod, "GET")
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"空课文","version":1,"sentences":[],"progress":null}"#.utf8)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        await model.activate()
        model.selectSentence(0)
        // 空课文没有合法 sentenceIndex，“标记完成”也不能绕过相同约束。
        await model.markCompleted()
        XCTAssertFalse(model.completed)
        XCTAssertFalse(model.isSavingCompletion)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertNil(model.highlightedSentenceIndex)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testSingleSentenceBoundaryRestoresSavedSentenceBeforePlaybackTicks() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/media") == true || request.httpMethod == "PUT" {
                return MockHTTPResponse(statusCode: 204)
            }
            // 上次停在第一句末尾；同一毫秒也是第二句起点，不能只靠时间轴覆盖保存的句子索引。
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"边界","version":1,"sentences":[{"text":"One","translation":"一","startMs":0,"endMs":1000},{"text":"Two","translation":"二","startMs":1000,"endMs":2000},{"text":"Three","translation":"三","startMs":2000,"endMs":3000}],"progress":{"contentVersion":1,"sentenceIndex":0,"positionMs":1000,"completed":false}}"#.utf8)])
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        await model.activate(autoNext: false)
        // 模拟 AVPlayer 准备完成后的恢复回调，不需要真实音频文件或扬声器。
        model.updatePlaybackPosition(1000)
        XCTAssertEqual(model.currentSentenceIndex, 0)
        XCTAssertEqual(model.highlightedSentenceIndex, 0)
        model.selectSentence(model.currentSentenceIndex + 1, autoNext: false)
        XCTAssertEqual(model.currentSentenceIndex, 1, "盲听的下一句不能跳过第二句")
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    func testPlaybackGapClearsHighlightButKeepsLastValidIndex() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"时间轴","version":1,"sentences":[{"text":"One","translation":"一","startMs":100,"endMs":200},{"text":"Two","translation":"二","startMs":300,"endMs":400}],"progress":null}"#.utf8)])
        }
        let model = LessonModel(lessonId: "10", service: lessonsTestService(harness))
        await model.activate()
        model.updatePlaybackPosition(350)
        XCTAssertEqual(model.highlightedSentenceIndex, 1)
        model.updatePlaybackPosition(450)
        XCTAssertNil(model.highlightedSentenceIndex)
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.positionMs, 450)
    }

    func testMediaFailureLeavesReadableLessonAndRetryMessage() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 500) }
            return MockHTTPResponse(chunks: [Data(readingFixture.utf8)])
        }
        let model = LessonModel(lessonId: "10", service: lessonsTestService(harness))
        await model.activate()
        XCTAssertNotNil(model.lesson)
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.audioErrorMessage)
        XCTAssertFalse(model.isLoadingAudio)
        XCTAssertFalse(model.audio.isReady)
    }
}

/// 无媒体也可能存在旧的毫秒位置；选择无时间轴的句子只改变句子索引，不能凭空推算时间。
private let readingFixture = #"{"id":"10","courseId":"7","title":"阅读","version":2,"sentences":[{"text":"One","translation":"一","startMs":null,"endMs":null},{"text":"Two","translation":"二","startMs":null,"endMs":null}],"progress":{"contentVersion":2,"sentenceIndex":1,"positionMs":150,"completed":false}}"#

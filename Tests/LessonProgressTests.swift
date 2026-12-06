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
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertNil(model.highlightedSentenceIndex)
        XCTAssertEqual(harness.requests.count, 2)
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

import Foundation
import XCTest
@testable import EnglishLearning

/// 播放测试使用真实 TTSReadingModel 与队列，但将最终音频句柄替换成可观察的假对象。
/// 不申请麦克风、不访问真实 TTS，也不依赖 Simulator 的扬声器状态。
@MainActor
final class DictationPlaybackTests: XCTestCase {
    func testMediaRangeClipsEndAndRejectsMissingInvalidOrOutOfFileTimeline() {
        // 直接验证播放按钮和实际播放共同使用的区间，避免依赖 AVPlayer 的异步时钟做脆弱断言。
        let sentence = LessonSentence(text: "Hello", translation: "", startMs: 1_000, endMs: 7_000)
        let clipped = DictationMediaRange(sentence: sentence, durationMs: 5_000)
        XCTAssertEqual(clipped?.startMs, 1_000)
        XCTAssertEqual(clipped?.endMs, 5_000)
        let full = DictationMediaRange(sentence: sentence, durationMs: 8_000)
        XCTAssertEqual(full?.endMs, 7_000)
        for (start, end) in [(nil, 1_000), (0, nil), (-1, 100), (500, 500), (600, 500), (5_000, 6_000), (6_000, 7_000)] as [(Int?, Int?)] {
            XCTAssertNil(DictationMediaRange(sentence: LessonSentence(text: "Hello", translation: "", startMs: start, endMs: end), durationMs: 5_000))
        }
        XCTAssertNil(DictationMediaRange(sentence: sentence, durationMs: 0))
    }

    func testConfirmedMissingMediaReadsOnlySelectedOriginalSentenceAndReplayDisposesOldGroup() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/lessons/10/media")
            return MockHTTPResponse(statusCode: 204)
        }
        var groups: [DictationAudioGroup] = []
        let reading = TTSReadingModel(status: { true }, prepare: { text, _, _, _ in
            let group = DictationAudioGroup(text: text)
            groups.append(group)
            return group
        })
        let lesson = dictationTestLesson()
        let model = DictationPlaybackModel(lesson: lesson, service: LessonsService(client: dictationTestClient(harness)), reading: reading)
        defer { model.deactivate() }
        await model.load()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.media)
        XCTAssertTrue(model.canPlay(lesson.sentences[1]))
        model.play(index: 1)
        XCTAssertEqual(groups.map(\.text), ["Good morning."], "不能把整篇或下一句交给队列")
        XCTAssertEqual(groups.map(\.playCount), [1])
        model.play(index: 1)
        XCTAssertEqual(groups.map(\.text), ["Good morning.", "Good morning."])
        XCTAssertTrue(groups[0].disposed)
        XCTAssertEqual(groups[1].playCount, 1)
        model.stop()
        XCTAssertTrue(groups[1].disposed)
        XCTAssertFalse(reading.isReading)
        model.play(index: 0)
        XCTAssertEqual(groups.last?.text, "Hello, world!")
        model.deactivate()
        XCTAssertTrue(groups.allSatisfy(\.disposed))
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.canPlay(lesson.sentences[0]))
        model.play(index: 0)
        XCTAssertEqual(groups.count, 3, "离页后不得重新播放")
    }

    func testMediaQueryFailureNeverFallsBackToTTSAndExplicitRetryCanRecover() async throws {
        let requests = DictationRequestCounter()
        let harness = try NetworkTestHarness { _ in
            requests.next() == 1 ? MockHTTPResponse(statusCode: 503) : MockHTTPResponse(chunks: [Data("null".utf8)])
        }
        var capabilityCalls = 0
        var preparedTexts: [String] = []
        let reading = TTSReadingModel(status: { capabilityCalls += 1; return true }, prepare: { text, _, _, _ in
            preparedTexts.append(text)
            return DictationAudioGroup(text: text)
        })
        let lesson = dictationTestLesson()
        let model = DictationPlaybackModel(lesson: lesson, service: LessonsService(client: dictationTestClient(harness)), reading: reading)
        defer { model.deactivate() }
        await model.load()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertEqual(capabilityCalls, 0)
        model.play(index: 0)
        XCTAssertTrue(preparedTexts.isEmpty)
        await model.load()
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(capabilityCalls, 1)
        model.play(index: 0)
        XCTAssertEqual(preparedTexts, ["Hello, world!"])
    }

    func testExistingMediaWithDownloadFailureNeverUsesTTS() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/lessons/10/media" {
                return MockHTTPResponse(chunks: [Data(#"{"id":"99","lessonId":"10","originalName":"lesson.mp3","contentType":"audio/mpeg"}"#.utf8)])
            }
            throw URLError(.notConnectedToInternet)
        }
        var capabilityCalls = 0
        let reading = TTSReadingModel(status: { capabilityCalls += 1; return true }, prepare: { text, _, _, _ in
            XCTFail("下载失败不应触发 TTS")
            return DictationAudioGroup(text: text)
        })
        let lesson = dictationTestLesson()
        let model = DictationPlaybackModel(lesson: lesson, service: LessonsService(client: dictationTestClient(harness)), reading: reading)
        defer { model.deactivate() }
        await model.load()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.canPlay(lesson.sentences[0]))
        XCTAssertEqual(capabilityCalls, 0)
        model.play(index: 0)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testUnconfiguredTTSKeepsPlaybackDisabled() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 204) }
        let reading = TTSReadingModel(status: { false }, prepare: { text, _, _, _ in
            XCTFail("未配置的朗读不能创建音频组")
            return DictationAudioGroup(text: text)
        })
        let lesson = dictationTestLesson()
        let model = DictationPlaybackModel(lesson: lesson, service: LessonsService(client: dictationTestClient(harness)), reading: reading)
        defer { model.deactivate() }
        await model.load()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.canPlay(lesson.sentences[0]))
        XCTAssertNotNil(reading.notice)
        model.play(index: 0)
    }

    func testLeavingWhileMediaRequestIsPendingCannotInstallOrStartPlayback() async throws {
        let started = expectation(description: "媒体查询已开始")
        let harness = try NetworkTestHarness { _ in
            started.fulfill()
            return MockHTTPResponse(keepsConnectionOpen: true)
        }
        let lesson = dictationTestLesson()
        let model = DictationPlaybackModel(lesson: lesson, service: LessonsService(client: dictationTestClient(harness)))
        let task = Task { await model.load() }
        // 测试提前失败时同样关闭长连接与播放器，不把清理责任留给下一个测试。
        defer { task.cancel(); model.deactivate() }
        await fulfillment(of: [started], timeout: 2)
        model.deactivate()
        task.cancel()
        await task.value
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.audio.isPlaying)
        XCTAssertFalse(model.reading.isReading)
        XCTAssertNil(model.errorMessage)
    }
}

@MainActor
private final class DictationAudioGroup: TTSPlaybackGroup {
    let text: String
    private(set) var playCount = 0
    private(set) var disposed = false

    init(text: String) { self.text = text }
    func play() { playCount += 1 }
    func dispose() { disposed = true }
}

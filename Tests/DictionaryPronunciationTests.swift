import AVFoundation
import Combine
import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class DictionaryPronunciationTests: XCTestCase {
    func testRecordedAudioUsesSelectedAccentAndDoesNotStartTTS() throws {
        let factory = DictionaryPlaybackFactory()
        let model = factory.model()
        let word = try dictionaryTestWord()
        model.play(word: word, accent: .uk)
        XCTAssertEqual(factory.recorded.count, 1)
        XCTAssertEqual(factory.requests.first?.0, word.id)
        XCTAssertEqual(factory.requests.first?.1, .uk)
        XCTAssertEqual(model.source, .recorded)
        XCTAssertTrue(model.isBusy)
        XCTAssertFalse(model.isPlaying, "下载开始不代表已经有声音")
        factory.recorded[0].started()
        XCTAssertTrue(model.isPlaying)
        factory.recorded[0].done()
        XCTAssertFalse(model.isBusy)
        XCTAssertFalse(model.isPlaying)
        XCTAssertTrue(factory.synthesized.isEmpty)
        XCTAssertEqual(factory.recorded[0].disposeCount, 1)
    }

    func testDownloadOrPlaybackFailureFallsBackOnlyOnceAndUsesCanonicalWord() throws {
        for hadStarted in [false, true] {
            let factory = DictionaryPlaybackFactory()
            let model = factory.model()
            model.play(word: try dictionaryTestWord(word: "run"), accent: .us)
            let recorded = factory.recorded[0]
            if hadStarted { recorded.started() }
            recorded.failed()
            XCTAssertEqual(model.source, .tts)
            XCTAssertEqual(factory.ttsWords, ["run"], "回落应朗读服务端词头，不使用用户输入的词形")
            XCTAssertEqual(recorded.disposeCount, 1)
            XCTAssertEqual(factory.synthesized[0].playCount, 1)
            XCTAssertEqual(model.notice, "真人发音暂不可用，已改用合成朗读。")
            recorded.failed()
            recorded.done()
            XCTAssertEqual(factory.synthesized.count, 1, "旧音频重复报错不能再建 TTS")
            factory.synthesized[0].started()
            XCTAssertTrue(model.isPlaying)
            factory.synthesized[0].done()
            XCTAssertFalse(model.isBusy)
            XCTAssertEqual(model.source, .tts)
        }
    }

    func testTTSFailureFinishesAndNextClickRetriesRecordedAudio() throws {
        let factory = DictionaryPlaybackFactory()
        let model = factory.model()
        let word = try dictionaryTestWord()
        model.play(word: word, accent: .us)
        factory.recorded[0].failed()
        factory.synthesized[0].failed()
        XCTAssertFalse(model.isBusy)
        XCTAssertFalse(model.isPlaying)
        XCTAssertEqual(model.notice, "发音播放失败，请稍后重试。")
        XCTAssertEqual(factory.synthesized[0].disposeCount, 1)
        model.play(word: word, accent: .uk)
        XCTAssertEqual(factory.recorded.count, 2)
        XCTAssertEqual(model.source, .recorded)
        XCTAssertNil(model.notice)
    }

    func testSwitchingWordOrAccentAndStoppingInvalidatesOldCallbacks() throws {
        let factory = DictionaryPlaybackFactory()
        let model = factory.model()
        model.play(word: try dictionaryTestWord(id: "1"), accent: .us)
        let old = factory.recorded[0]
        model.play(word: try dictionaryTestWord(id: "2"), accent: .uk)
        XCTAssertEqual(old.disposeCount, 1)
        old.failed()
        old.started()
        old.done()
        XCTAssertTrue(factory.synthesized.isEmpty)
        XCTAssertTrue(model.isBusy)
        XCTAssertFalse(model.isPlaying)
        model.stop()
        factory.recorded[1].failed()
        XCTAssertTrue(factory.synthesized.isEmpty)
        XCTAssertNil(model.source)
        XCTAssertFalse(model.isBusy)
    }

    func testSynchronousFactoryFailureDoesNotResurrectRecordedHandle() throws {
        var obsolete: DictionaryPlaybackStub?
        var fallback: DictionaryPlaybackStub?
        let model = DictionaryPronunciationModel(recorded: { _, _, started, done, failed in
            let group = DictionaryPlaybackStub(started: started, done: done, failed: failed)
            obsolete = group
            failed()
            return group
        }, tts: { _, _, started, done, failed in
            let group = DictionaryPlaybackStub(started: started, done: done, failed: failed)
            fallback = group
            return group
        })
        model.play(word: try dictionaryTestWord(), accent: .us)
        XCTAssertEqual(obsolete?.playCount, 0)
        XCTAssertEqual(obsolete?.disposeCount, 1)
        XCTAssertEqual(fallback?.playCount, 1)
        XCTAssertEqual(model.source, .tts)
        model.stop()
        XCTAssertEqual(fallback?.disposeCount, 1)
    }

    func testUnpluggingHeadphonesOrInterruptionStopsBothSourcesWithoutFallback() async throws {
        let events: [(Notification.Name, [String: Any])] = [
            (AVAudioSession.routeChangeNotification,
             [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue]),
            (AVAudioSession.interruptionNotification,
             [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        ]
        for useTTS in [false, true] {
            for (name, info) in events {
                let center = NotificationCenter()
                let factory = DictionaryPlaybackFactory()
                let model = factory.model(notificationCenter: center)
                model.play(word: try dictionaryTestWord(), accent: .us)
                if useTTS { factory.recorded[0].failed() }
                let active = useTTS ? factory.synthesized[0] : factory.recorded[0]
                active.started()
                let stopped = expectation(description: "音频中断或拔耳机后停止")
                let observation = model.$isBusy.dropFirst().sink { busy in if !busy { stopped.fulfill() } }
                // 注入独立通知中心，测试不会影响其他用例或真正改变系统音频路由。
                center.post(name: name, object: nil, userInfo: info)
                await fulfillment(of: [stopped], timeout: 2)
                observation.cancel()
                XCTAssertNil(model.source)
                XCTAssertFalse(model.isPlaying)
                XCTAssertEqual(active.disposeCount, 1)
                active.failed()
                XCTAssertEqual(factory.synthesized.count, useTTS ? 1 : 0, "中断不是失败回落，不能从扬声器继续播")
            }
        }
    }

    func testW2NetworkFailureFallsBackThroughRealServiceWithoutExternalRequests() async throws {
        let fallbackStarted = expectation(description: "W2 返回 503 后触发 TTS")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/words/123/pronunciation")
            XCTAssertEqual(request.url?.query, "accent=uk")
            return MockHTTPResponse(statusCode: 503)
        }
        let service = dictionaryTestService(harness)
        var ttsWord: String?
        let model = DictionaryPronunciationModel(recorded: { word, accent, started, done, failed in
            DictionaryRecordedAudio(download: { try await service.pronunciation(id: word.id, accent: accent) },
                                    started: started, done: done, failed: failed)
        }, tts: { word, _, started, done, failed in
            ttsWord = word.word
            fallbackStarted.fulfill()
            return DictionaryPlaybackStub(started: started, done: done, failed: failed)
        })
        defer { model.stop() }
        model.play(word: try dictionaryTestWord(id: "123"), accent: .uk)
        await fulfillment(of: [fallbackStarted], timeout: 2)
        XCTAssertEqual(ttsWord, "run")
        XCTAssertEqual(model.source, .tts)
        XCTAssertEqual(harness.requests.count, 1)
    }
}

/// 假播放器只记录调用并暴露回调；测试不会激活麦克风、扬声器或真实 TTS 服务。
@MainActor
private final class DictionaryPlaybackStub: TTSPlaybackGroup {
    let started: () -> Void
    let done: () -> Void
    let failed: () -> Void
    private(set) var playCount = 0
    private(set) var disposeCount = 0

    init(started: @escaping () -> Void, done: @escaping () -> Void, failed: @escaping () -> Void) {
        self.started = started
        self.done = done
        self.failed = failed
    }

    func play() { playCount += 1 }
    func dispose() { disposeCount += 1 }
}

@MainActor
private final class DictionaryPlaybackFactory {
    var recorded: [DictionaryPlaybackStub] = []
    var synthesized: [DictionaryPlaybackStub] = []
    var requests: [(String, DictionaryAccent)] = []
    var ttsWords: [String] = []

    func model(notificationCenter: NotificationCenter = NotificationCenter()) -> DictionaryPronunciationModel {
        DictionaryPronunciationModel(recorded: { word, accent, started, done, failed in
            let group = DictionaryPlaybackStub(started: started, done: done, failed: failed)
            self.requests.append((word.id, accent))
            self.recorded.append(group)
            return group
        }, tts: { word, _, started, done, failed in
            let group = DictionaryPlaybackStub(started: started, done: done, failed: failed)
            self.ttsWords.append(word.word)
            self.synthesized.append(group)
            return group
        }, notificationCenter: notificationCenter)
    }
}

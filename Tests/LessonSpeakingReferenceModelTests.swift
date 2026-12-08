import AVFoundation
import Combine
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import EnglishLearning

/// 网络继续走项目现有 URLProtocol 桩和真实 APIClient；媒体使用本地生成的标准 WAV。
/// TTS 只替换最终音频句柄，不请求麦克风，也不会访问真实后端或合成服务。
@MainActor
final class LessonSpeakingReferenceModelTests: XCTestCase {
    func testMissingMediaReadsOnlyTargetAndCachesQueryAcrossReplay() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/lessons/10/media")
            return MockHTTPResponse(statusCode: 204)
        }
        var groups: [SpeakingReferenceAudioGroup] = []
        let reading = TTSReadingModel(status: { true }, prepare: { text, _, done, _ in
            let group = SpeakingReferenceAudioGroup(text: text, done: done)
            groups.append(group)
            return group
        })
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness, reading: reading)
        defer { model.deactivate() }
        await model.play(target(lesson, index: 1))
        XCTAssertEqual(groups.map(\.text), ["Good morning."])
        XCTAssertEqual(groups.map(\.playCount), [1])
        XCTAssertFalse(model.isLoading)
        groups[0].done()
        XCTAssertFalse(reading.isReading)
        XCTAssertEqual(groups.count, 1, "句末不能自动生成下一句或循环本句")
        await model.play(target(lesson, index: 0))
        XCTAssertEqual(groups.map(\.text), ["Good morning.", "Hello, world!"])
        model.stop()
        XCTAssertTrue(groups.allSatisfy(\.disposed))
        XCTAssertFalse(reading.isReading)
        XCTAssertEqual(harness.requests.count, 1, "确认无媒体后，重听和换句都复用查询结果")
    }

    func testMediaPlaysNonzeroSentenceOnceAndReusesDownload() async throws {
        let harness = try mediaHarness()
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness)
        defer { model.deactivate() }
        // 另一个播放器代表正文偏好；原句模型不共享它，也不修改全局循环设置。
        let bodyAudio = LessonAudioPlayer()
        bodyAudio.cycleLoopMode()
        bodyAudio.setRate(1.5)
        defer { bodyAudio.reset() }
        var positions: [Int] = []
        let observation = model.audio.$positionMs.sink { positions.append($0) }
        defer { observation.cancel() }
        await model.play(target(lesson, index: 1))
        await waitUntilStopped(model.audio, at: 1_000)
        XCTAssertTrue(positions.contains { (699...701).contains($0) }, "必须定位到第二句开头")
        XCTAssertLessThanOrEqual(positions.max() ?? 0, 1_001, "不能漏播下一句")
        XCTAssertEqual(model.audio.loopMode, .off)
        XCTAssertEqual(bodyAudio.loopMode, .sentence)
        XCTAssertEqual(bodyAudio.rate, 1.5)
        await model.play(target(lesson, index: 0))
        await waitUntilStopped(model.audio, at: 500)
        XCTAssertEqual(harness.requests.map { $0.url!.path }, [
            "/api/v1/lessons/10/media", "/api/v1/media/99/content"
        ], "重听不能重复下载，更不能请求正文进度接口")
    }

    func testExistingMediaRejectsMissingAndOutOfFileTimelineWithoutTTS() async throws {
        let harness = try mediaHarness()
        let reading = TTSReadingModel(status: {
            XCTFail("存在媒体时不能查询 TTS 能力")
            return true
        }, prepare: { text, _, done, _ in
            XCTFail("坏时间轴不能触发整篇播放或 TTS")
            return SpeakingReferenceAudioGroup(text: text, done: done)
        })
        let lesson = dictationTestLesson(sentences: [
            LessonSentence(text: "Untimed", translation: "", startMs: nil, endMs: nil),
            LessonSentence(text: "Outside", translation: "", startMs: 2_000, endMs: 2_500)
        ])
        let model = makeModel(lesson, harness: harness, reading: reading)
        defer { model.deactivate() }
        for index in lesson.sentences.indices {
            await model.play(target(lesson, index: index))
            XCTAssertEqual(model.message, "本句没有可用的音频时间轴，暂时无法播放原句。")
            XCTAssertFalse(model.audio.wantsPlayback)
            XCTAssertFalse(model.audio.isPlaying)
            XCTAssertFalse(reading.isReading)
        }
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testMediaSentenceEndIsClippedToActualFile() async throws {
        let harness = try mediaHarness()
        let lesson = dictationTestLesson(sentences: [
            LessonSentence(text: "Last", translation: "", startMs: 1_700, endMs: 9_000)
        ])
        let model = makeModel(lesson, harness: harness)
        defer { model.deactivate() }
        await model.play(target(lesson, index: 0))
        await waitUntilStopped(model.audio, at: 2_000)
        XCTAssertNil(model.message)
        XCTAssertLessThanOrEqual(model.audio.positionMs, 2_000)
    }

    func testStopDuringDownloadPreventsLatePlaybackAndKeepsCache() async throws {
        let started = expectation(description: "下载已开始，响应暂未返回")
        let gate = DispatchSemaphore(value: 0)
        let harness = try mediaHarness(beforeDownload: {
            started.fulfill()
            // 这里只阻塞后台 URLProtocol 回调；主线程仍可执行 stop 并释放闸门。
            // 超时保护防止断言失败后永久挂住测试进程。
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
        })
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness)
        let task = Task { await model.play(target(lesson, index: 1)) }
        defer { gate.signal(); task.cancel(); model.deactivate() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isLoading)
        model.stop()
        XCTAssertFalse(model.isLoading)
        let unexpected = expectation(description: "迟到下载不能开始播放")
        unexpected.isInverted = true
        let observation = model.audio.$isPlaying.filter { $0 }.sink { _ in unexpected.fulfill() }
        gate.signal()
        await task.value
        await fulfillment(of: [unexpected], timeout: 0.2)
        observation.cancel()
        XCTAssertFalse(model.audio.wantsPlayback)
        XCTAssertNil(model.message)
        // 新的主动点击仍可使用刚才已完成的缓存，证明 stop 没把模型永久禁用。
        await model.play(target(lesson, index: 0))
        await waitUntilStopped(model.audio, at: 500)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testStopDuringPreparationCancelsPendingAutoPlay() async throws {
        let harness = try mediaHarness()
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness)
        defer { model.deactivate() }
        var stoppedDuringPreparation = false
        // duration 在 prepare 读取 asset 后、安装 AVPlayerItem 前发布；在这里同步 stop，
        // 可以精确制造“下载已完成但播放器尚未就绪”的窗口，不靠固定 sleep 猜时机。
        let durationObservation = model.audio.$durationMs.filter { $0 > 0 }.prefix(1).sink { _ in
            stoppedDuringPreparation = true
            model.stop()
        }
        defer { durationObservation.cancel() }
        let unexpected = expectation(description: "准备完成后不能恢复已撤销的播放")
        unexpected.isInverted = true
        let playingObservation = model.audio.$isPlaying.filter { $0 }.sink { _ in unexpected.fulfill() }
        defer { playingObservation.cancel() }
        await model.play(target(lesson, index: 0))
        await fulfillment(of: [unexpected], timeout: 0.3)
        XCTAssertTrue(stoppedDuringPreparation)
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.audio.wantsPlayback)
    }

    func testLatestSelectionWinsWhileSharingPendingDownload() async throws {
        let started = expectation(description: "首次点击正在下载")
        let gate = DispatchSemaphore(value: 0)
        let harness = try mediaHarness(beforeDownload: {
            started.fulfill()
            XCTAssertEqual(gate.wait(timeout: .now() + 5), .success)
        })
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness)
        let first = Task { await model.play(target(lesson, index: 0)) }
        defer { gate.signal(); first.cancel(); model.deactivate() }
        await fulfillment(of: [started], timeout: 2)
        let selected = expectation(description: "新点击已进入加载状态")
        // 第二次 play 先 stop（false），再开始等待（true），此事件证明旧代次已经失效。
        let observation = model.$isLoading.dropFirst().filter { $0 }.prefix(1).sink { _ in selected.fulfill() }
        let second = Task { await model.play(target(lesson, index: 1)) }
        defer { second.cancel(); observation.cancel() }
        await fulfillment(of: [selected], timeout: 2)
        gate.signal()
        await first.value
        await second.value
        await waitUntilStopped(model.audio, at: 1_000)
        XCTAssertEqual(harness.requests.count, 2, "两次点击共享一次查询和下载")
    }

    func testStopDuringTTSCapabilityCheckNeverCreatesSpeech() async throws {
        let started = expectation(description: "TTS 能力查询已挂起")
        var continuation: CheckedContinuation<Bool, Never>?
        let reading = TTSReadingModel(status: {
            await withCheckedContinuation { pending in
                continuation = pending
                started.fulfill()
            }
        }, prepare: { text, _, done, _ in
            XCTFail("停止后迟到的能力结果不能创建语音")
            return SpeakingReferenceAudioGroup(text: text, done: done)
        })
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 204) }
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness, reading: reading)
        let task = Task { await model.play(target(lesson, index: 0)) }
        defer { task.cancel(); model.deactivate() }
        await fulfillment(of: [started], timeout: 2)
        model.stop()
        continuation?.resume(returning: true)
        continuation = nil
        await task.value
        XCTAssertFalse(reading.isReading)
        XCTAssertFalse(reading.configured)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.message)
    }

    func testQueryFailureDoesNotUseTTSAndExplicitRetryRecovers() async throws {
        let counter = DictationRequestCounter()
        let harness = try NetworkTestHarness { _ in
            counter.next() == 1 ? MockHTTPResponse(statusCode: 503) : MockHTTPResponse(statusCode: 204)
        }
        var capabilityCalls = 0
        let reading = TTSReadingModel(status: { capabilityCalls += 1; return true }, prepare: { text, _, done, _ in
            SpeakingReferenceAudioGroup(text: text, done: done)
        })
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness, reading: reading)
        defer { model.deactivate() }
        await model.play(target(lesson, index: 0))
        XCTAssertNotNil(model.message)
        XCTAssertEqual(capabilityCalls, 0)
        await model.play(target(lesson, index: 0))
        XCTAssertNil(model.message)
        XCTAssertTrue(reading.isReading)
        XCTAssertEqual(capabilityCalls, 1)
    }

    func testDownloadFailureNeverUsesTTSAndRetryReusesMediaIdentity() async throws {
        let counter = DictationRequestCounter()
        let data = try silentWAV()
        let mime = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/lessons/10/media" { return Self.mediaResponse() }
            return counter.next() == 1 ? MockHTTPResponse(statusCode: 503)
                : MockHTTPResponse(headers: ["Content-Type": mime], chunks: [data])
        }
        let reading = TTSReadingModel(status: {
            XCTFail("媒体下载失败不能改用 TTS")
            return true
        }, prepare: { text, _, done, _ in SpeakingReferenceAudioGroup(text: text, done: done) })
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness, reading: reading)
        defer { model.deactivate() }
        await model.play(target(lesson, index: 0))
        XCTAssertNotNil(model.message)
        await model.play(target(lesson, index: 0))
        await waitUntilStopped(model.audio, at: 500)
        XCTAssertNil(model.message)
        XCTAssertEqual(harness.requests.filter { $0.url?.path == "/api/v1/lessons/10/media" }.count, 1)
        XCTAssertEqual(harness.requests.count, 3)
    }

    func testTTSFailureIsForwardedAndStopDisposesSpeech() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 204) }
        var failSpeech: (() -> Void)?
        var group: SpeakingReferenceAudioGroup?
        let reading = TTSReadingModel(status: { true }, prepare: { text, _, done, failed in
            failSpeech = failed
            let handle = SpeakingReferenceAudioGroup(text: text, done: done)
            group = handle
            return handle
        })
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness, reading: reading)
        defer { model.deactivate() }
        await model.play(target(lesson, index: 0))
        // 错误发生在 play 返回后，必须通过 Combine 转发，页面才看得到异步合成失败。
        failSpeech?()
        XCTAssertEqual(model.message, "朗读失败，请检查网络或稍后重试。")
        XCTAssertTrue(group?.disposed == true)
        XCTAssertFalse(reading.isReading)
        model.stop()
        XCTAssertFalse(model.isLoading)
    }

    func testDeactivateCancelsPendingQueryAndClearsState() async throws {
        let started = expectation(description: "媒体查询仍在等待响应")
        let cancelled = expectation(description: "退出后网络连接被取消")
        let harness = try NetworkTestHarness { _ in
            started.fulfill()
            return MockHTTPResponse(keepsConnectionOpen: true, onStop: { cancelled.fulfill() })
        }
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness)
        let task = Task { await model.play(target(lesson, index: 0)) }
        defer { task.cancel(); model.deactivate() }
        await fulfillment(of: [started], timeout: 2)
        // 与 stop 保留缓存不同，真正退出主动取消网络；迟到错误不能重新显示加载失败。
        model.deactivate()
        await fulfillment(of: [cancelled], timeout: 2)
        await task.value
        XCTAssertFalse(model.isLoading)
        XCTAssertFalse(model.audio.isReady)
        XCTAssertFalse(model.audio.wantsPlayback)
        XCTAssertFalse(model.reading.isReading)
        XCTAssertNil(model.message)
    }

    func testStaleTargetIsRejectedBeforeAnyNetworkRequest() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("无效目标不能查询媒体")
            return MockHTTPResponse(statusCode: 204)
        }
        let lesson = dictationTestLesson()
        let model = makeModel(lesson, harness: harness)
        defer { model.deactivate() }
        let staleTargets = [
            SpeakingTarget(contentVersion: lesson.version - 1, sentenceIndex: 0, text: lesson.sentences[0].text),
            SpeakingTarget(contentVersion: lesson.version, sentenceIndex: -1, text: "Old"),
            SpeakingTarget(contentVersion: lesson.version, sentenceIndex: 200, text: "Old"),
            SpeakingTarget(contentVersion: lesson.version, sentenceIndex: 0, text: "Old")
        ]
        for stale in staleTargets {
            await model.play(stale)
            XCTAssertNotNil(model.message)
            XCTAssertFalse(model.isLoading)
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    private func makeModel(_ lesson: LessonDetail, harness: NetworkTestHarness,
                           reading: TTSReadingModel? = nil) -> LessonSpeakingReferenceModel {
        LessonSpeakingReferenceModel(lesson: lesson, service: LessonsService(client: dictationTestClient(harness)), reading: reading)
    }

    private func target(_ lesson: LessonDetail, index: Int) -> SpeakingTarget {
        SpeakingTarget(contentVersion: lesson.version, sentenceIndex: index, text: lesson.sentences[index].text)
    }

    private func mediaHarness(beforeDownload: @escaping () -> Void = {}) throws -> NetworkTestHarness {
        let data = try silentWAV()
        let mime = try XCTUnwrap(UTType.wav.preferredMIMEType)
        return try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10/media": return Self.mediaResponse()
            case "/api/v1/media/99/content":
                beforeDownload()
                return MockHTTPResponse(headers: ["Content-Type": mime], chunks: [data])
            default:
                XCTFail("听原句不能发出正文进度或其他意外请求")
                return MockHTTPResponse(statusCode: 404)
            }
        }
    }

    // 网络桩从后台线程调用此纯数据工厂；显式 nonisolated 避免访问测试类的 MainActor 状态。
    nonisolated private static func mediaResponse() -> MockHTTPResponse {
        MockHTTPResponse(chunks: [Data(#"{"id":"99","lessonId":"10","originalName":"lesson.wav","contentType":"audio/wav"}"#.utf8)])
    }

    private func silentWAV() throws -> Data {
        // 两秒静音覆盖多句范围；写句柄先退出作用域，确保读取的是包含完整文件头的 WAV。
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData?[0]).initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private func waitUntilStopped(_ audio: LessonAudioPlayer, at end: Int) async {
        let stopped = expectation(description: "到达指定句末并停止")
        // seek 过程中也会发布 false，重播时还可能暂时保留上一句更大的结束位置。
        // 必须先观察到本次真正开播，再接收句末的 false，不能被旧位置骗过测试。
        var didStart = audio.isPlaying
        let observation = audio.$isPlaying.combineLatest(audio.$positionMs)
            .filter { playing, position in
                if playing { didStart = true }
                return didStart && !playing && position >= end - 1
            }.prefix(1).sink { _ in stopped.fulfill() }
        await fulfillment(of: [stopped], timeout: 5)
        observation.cancel()
        XCTAssertFalse(audio.wantsPlayback)
        let restart = expectation(description: "句末不循环")
        restart.isInverted = true
        let restartObservation = audio.$isPlaying.filter { $0 }.sink { _ in restart.fulfill() }
        await fulfillment(of: [restart], timeout: 0.2)
        restartObservation.cancel()
    }
}

/// 可记录播放次数和释放状态的 TTS 句柄；done 由测试主动触发，精确验证是否自动播下一句。
@MainActor
private final class SpeakingReferenceAudioGroup: TTSPlaybackGroup {
    let text: String
    let done: () -> Void
    private(set) var playCount = 0
    private(set) var disposed = false

    init(text: String, done: @escaping () -> Void) {
        self.text = text
        self.done = done
    }

    func play() { playCount += 1 }
    func dispose() { disposed = true }
}

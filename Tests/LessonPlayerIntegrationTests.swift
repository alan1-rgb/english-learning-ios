import AVFoundation
import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 用进程内 HTTP 夹具和本地静音音频贯通 LessonModel → LessonAudioPlayer。
/// 这些测试验证用户入口的真实联动，不访问后端、不申请麦克风，也不等同于真机验收。
@MainActor
final class LessonPlayerIntegrationTests: XCTestCase {
    func testCyclingWhilePausedPreservesPauseAndRestoresAutoNextBoundary() async throws {
        let (model, harness) = try await preparedModel()
        defer { model.deactivate(); withExtendedLifetime(harness) {} }
        var playIntents = 0
        model.audio.onWillPlay = { playIntents += 1 }
        for expected in [LessonLoopMode.sentence, .lesson, .off] {
            model.cycleLoopMode(autoNext: false)
            XCTAssertEqual(model.audio.loopMode, expected)
            XCTAssertFalse(model.audio.isPlaying)
        }
        XCTAssertEqual(playIntents, 0, "暂停时连续点循环按钮不得开播")
        // 切回不循环后仍应遵守 autoNext=false，不能遗留单句循环或整篇播放。
        model.selectSentence(0, autoNext: false)
        await waitUntilPlaying(model.audio)
        await waitUntilStopped(model.audio, at: 500)
        XCTAssertEqual(model.currentSentenceIndex, 0)
        XCTAssertLessThan(model.audio.positionMs, 550)
    }

    func testSentenceLoopOverridesBothAutoNextValuesAndSwitchingSentenceUsesNewRange() async throws {
        for autoNext in [false, true] {
            let (model, harness) = try await preparedModel()
            defer { model.deactivate(); withExtendedLifetime(harness) {} }
            model.cycleLoopMode(autoNext: autoNext)
            let repeated = expectation(description: "autoNext=\(autoNext) 仍在首句回跳")
            var reachedEnd = false
            var didRepeat = false
            let observation = model.audio.$positionMs.sink { position in
                XCTAssertLessThanOrEqual(position, 501, "不能越过首句边界才回跳")
                if position >= 499 { reachedEnd = true }
                if reachedEnd, !didRepeat, (99...101).contains(position) {
                    didRepeat = true
                    repeated.fulfill()
                }
            }
            model.selectSentence(0, autoNext: autoNext)
            await fulfillment(of: [repeated], timeout: 5)
            observation.cancel()
            XCTAssertEqual(model.currentSentenceIndex, 0, "单句循环不推进到下一句")
            model.selectSentence(1, autoNext: autoNext)
            await waitUntilPlaying(model.audio)
            XCTAssertEqual(model.audio.sentenceLoopRange?.startMs, 500)
            XCTAssertEqual(model.audio.sentenceLoopRange?.endMs, 900)
            XCTAssertEqual(model.currentSentenceIndex, 1)
            let secondRepeat = expectation(description: "切句后实际在第二句末回跳")
            var reachedSecondEnd = false
            var didRepeatSecond = false
            let secondObservation = model.audio.$positionMs.sink { position in
                XCTAssertLessThanOrEqual(position, 901, "第二句也必须在句末停止解码")
                if position >= 899 { reachedSecondEnd = true }
                if reachedSecondEnd, !didRepeatSecond, (499...501).contains(position) {
                    didRepeatSecond = true
                    secondRepeat.fulfill()
                }
            }
            await fulfillment(of: [secondRepeat], timeout: 5)
            secondObservation.cancel()
            // 离开单句模式后，autoNext=true 连播，false 则停在新句句末。
            model.cycleLoopMode(autoNext: autoNext)
            XCTAssertEqual(model.audio.loopMode, .lesson)
            await waitUntilPlaying(model.audio)
            if !autoNext {
                await waitUntilStopped(model.audio, at: 900)
                XCTAssertEqual(model.currentSentenceIndex, 1)
                XCTAssertLessThan(model.audio.positionMs, 950)
            } else {
                // 开启 autoNext 后离开单句模式，应真正越过旧句末，而非只改变按钮图标。
                let continued = expectation(description: "整篇模式越过第二句末尾")
                let continuation = model.audio.$positionMs.filter { $0 > 950 }.prefix(1)
                    .sink { _ in continued.fulfill() }
                await fulfillment(of: [continued], timeout: 5)
                continuation.cancel()
                model.cycleLoopMode(autoNext: true)
                XCTAssertEqual(model.audio.loopMode, .off)
                await waitUntilPlaying(model.audio)
                await waitUntilStopped(model.audio, at: model.audio.durationMs)
                XCTAssertGreaterThanOrEqual(model.audio.positionMs, model.audio.durationMs - 1)
            }
        }
    }

    func testUntimedSentenceClearsOldLoopAndPlaybackStaysPausedUntilValidSelection() async throws {
        let (model, harness) = try await preparedModel()
        defer { model.deactivate(); withExtendedLifetime(harness) {} }
        model.cycleLoopMode(autoNext: true)
        model.selectSentence(0, autoNext: true)
        await waitUntilPlaying(model.audio)
        model.selectSentence(2, autoNext: true)
        XCTAssertEqual(model.currentSentenceIndex, 2)
        XCTAssertTrue(model.sentenceLoopUnavailable)
        XCTAssertNil(model.audio.sentenceLoopRange, "无时间轴句子不能继续循环旧句")
        XCTAssertFalse(model.audio.isPlaying)
        model.togglePlayback(autoNext: true)
        XCTAssertFalse(model.audio.isPlaying, "autoNext=true 也不能绕过单句缺时间轴的降级")
        XCTAssertEqual(model.audio.loopMode, .sentence)
        model.selectSentence(1, autoNext: true)
        await waitUntilPlaying(model.audio)
        XCTAssertFalse(model.sentenceLoopUnavailable)
        XCTAssertEqual(model.audio.sentenceLoopRange?.startMs, 500)
    }

    func testScrubbingSelectsNewLoopAndGapPausesWithoutRepeatingOldRange() async throws {
        let (model, harness) = try await preparedModel()
        defer { model.deactivate(); withExtendedLifetime(harness) {} }
        model.cycleLoopMode(autoNext: true)
        model.selectSentence(0, autoNext: true)
        await waitUntilPlaying(model.audio)
        let moved = expectation(description: "拖动到第二句")
        let movedObservation = model.audio.$positionMs.filter { $0 == 600 }.prefix(1).sink { _ in moved.fulfill() }
        model.seek(to: 600, autoNext: true)
        await fulfillment(of: [moved], timeout: 5)
        movedObservation.cancel()
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.audio.sentenceLoopRange?.startMs, 500)
        let gap = expectation(description: "拖动到句子间隙")
        let gapObservation = model.audio.$positionMs.filter { $0 == 1_100 }.prefix(1).sink { _ in gap.fulfill() }
        model.seek(to: 1_100, autoNext: true)
        await fulfillment(of: [gap], timeout: 5)
        gapObservation.cancel()
        XCTAssertFalse(model.audio.isPlaying)
        XCTAssertNil(model.audio.sentenceLoopRange)
        XCTAssertNil(model.highlightedSentenceIndex)
        XCTAssertEqual(model.audio.loopMode, .sentence)
    }

    func testAudioRetryRebuildsSentenceRangeAfterFailureReset() async throws {
        let data = try silentAudioData()
        let lessonJSON = Self.lessonJSON
        var downloads = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/lessons/10" {
                return MockHTTPResponse(chunks: [Data(lessonJSON.utf8)])
            }
            if request.url?.path == "/api/v1/lessons/10/media" {
                return MockHTTPResponse(chunks: [Data(#"{"id":"99","lessonId":"10","originalName":"lesson.wav","contentType":"audio/wav"}"#.utf8)])
            }
            if request.url?.path == "/api/v1/media/99/content" {
                // 请求按 activate → retry 顺序串行发生；只在这个回调内读写下载计数。
                downloads += 1
                return downloads == 1 ? MockHTTPResponse(statusCode: 503)
                    : MockHTTPResponse(headers: ["Content-Type": "audio/wav"], chunks: [data])
            }
            return MockHTTPResponse(statusCode: 204)
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        retainNetworkUntilProgressSaved(model: model, service: service, harness: harness)
        defer { model.deactivate(); withExtendedLifetime(harness) {} }
        // 模拟同页重入保留的单句偏好，首次下载失败会清掉运行时范围。
        model.audio.cycleLoopMode()
        await model.activate()
        XCTAssertNotNil(model.audioErrorMessage)
        XCTAssertNil(model.audio.sentenceLoopRange)
        let ready = expectation(description: "重试后媒体就绪")
        let observation = model.audio.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
        defer { observation.cancel() }
        model.retryAudio()
        await fulfillment(of: [ready], timeout: 5)
        XCTAssertNil(model.audioErrorMessage)
        XCTAssertEqual(model.audio.loopMode, .sentence)
        XCTAssertEqual(model.audio.sentenceLoopRange?.startMs, 100)
        XCTAssertEqual(model.audio.sentenceLoopRange?.endMs, 500)
        model.togglePlayback(autoNext: true)
        await waitUntilPlaying(model.audio)
    }

    func testCyclingAfterSelectingUntimedSentencePreservesReadingSelection() async throws {
        let (model, harness) = try await preparedModel()
        defer { model.deactivate(); withExtendedLifetime(harness) {} }
        model.selectSentence(0, autoNext: true)
        await waitUntilPlaying(model.audio)
        model.selectSentence(2, autoNext: true)
        // 旧音频仍停在首句，切模式不得重新采样它并覆盖无时间轴句子的阅读选择。
        model.cycleLoopMode(autoNext: true)
        XCTAssertEqual(model.currentSentenceIndex, 2)
        XCTAssertTrue(model.sentenceLoopUnavailable)
        XCTAssertFalse(model.audio.wantsPlayback)
        XCTAssertFalse(model.audio.isPlaying)
        let changedSelection = expectation(description: "暂停切模式后的异步回调也不得覆盖无时间轴选句")
        changedSelection.isInverted = true
        let observation = model.$currentSentenceIndex.filter { $0 != 2 }.sink { _ in changedSelection.fulfill() }
        defer { observation.cancel() }
        model.cycleLoopMode(autoNext: true)
        XCTAssertEqual(model.currentSentenceIndex, 2)
        XCTAssertEqual(model.audio.loopMode, .lesson)
        model.cycleLoopMode(autoNext: false)
        XCTAssertEqual(model.currentSentenceIndex, 2)
        XCTAssertFalse(model.audio.isPlaying)
        await fulfillment(of: [changedSelection], timeout: 0.2)
    }

    func testModeChangeDuringPendingSeekKeepsPlayIntent() async throws {
        let (model, harness) = try await preparedModel()
        defer { model.deactivate(); withExtendedLifetime(harness) {} }
        model.selectSentence(1, autoNext: true)
        // 不让出 MainActor，确保模式切换发生在 seek 完成回调之前，稳定覆盖这个竞态窗口。
        XCTAssertFalse(model.audio.isPlaying)
        XCTAssertTrue(model.audio.wantsPlayback)
        model.cycleLoopMode(autoNext: true)
        XCTAssertTrue(model.audio.wantsPlayback)
        await waitUntilPlaying(model.audio)
        XCTAssertEqual(model.audio.loopMode, .sentence)
        XCTAssertEqual(model.audio.sentenceLoopRange?.startMs, 500)
        XCTAssertEqual(model.currentSentenceIndex, 1)
    }

    func testOverlappingTimelineKeepsExplicitLoopSentenceAcrossPauseAndResume() async throws {
        let (model, harness) = try await preparedModel(overlapping: true)
        defer { model.deactivate(); withExtendedLifetime(harness) {} }
        model.cycleLoopMode(autoNext: true)
        model.selectSentence(1, autoNext: true)
        await waitUntilPlaying(model.audio)
        // 首句覆盖第二句的全部时间，不能使用 firstIndex 把用户明确点选的第二句换成首句。
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.highlightedSentenceIndex, 1)
        model.audio.pause()
        model.togglePlayback(autoNext: true)
        await waitUntilPlaying(model.audio)
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.audio.sentenceLoopRange?.startMs, 500)
        XCTAssertEqual(model.audio.sentenceLoopRange?.endMs, 900)
    }

    private func waitUntilPlaying(_ audio: LessonAudioPlayer) async {
        let playing = expectation(description: "定位结束并开始播放")
        let observation = audio.$isPlaying.filter { $0 }.prefix(1).sink { _ in playing.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [playing], timeout: 5)
    }

    private func waitUntilStopped(_ audio: LessonAudioPlayer, at endMs: Int) async {
        let stopped = expectation(description: "真正到达指定句末后自动暂停")
        // seek 完成时会短暂发布 false；必须同时到达句末才算停止，不能让这个瞬态骗过测试。
        let observation = audio.$isPlaying.combineLatest(audio.$positionMs)
            .filter { !$0.0 && $0.1 >= endMs - 1 }.prefix(1).sink { _ in stopped.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertFalse(audio.wantsPlayback, "真正暂停必须清除待播放意图")
        let restart = expectation(description: "句末停止后不能再次开播")
        restart.isInverted = true
        let restartObservation = audio.$isPlaying.filter { $0 }.sink { _ in restart.fulfill() }
        defer { restartObservation.cancel() }
        await fulfillment(of: [restart], timeout: 0.2)
    }

    private func preparedModel(overlapping: Bool = false) async throws -> (LessonModel, NetworkTestHarness) {
        let data = try silentAudioData()
        // 在 MainActor 上先取出固定正文，再交给后台 URLProtocol 回调，避免跨 actor 读取类型属性。
        // 重叠夹具只延长首句，保留第二句 500...900 的实际循环边界。
        let lessonJSON = overlapping
            ? Self.lessonJSON.replacingOccurrences(of: "\"endMs\":500", with: "\"endMs\":1500") : Self.lessonJSON
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(lessonJSON.utf8)])
            case "/api/v1/lessons/10/media":
                return MockHTTPResponse(chunks: [Data(#"{"id":"99","lessonId":"10","originalName":"lesson.wav","contentType":"audio/wav"}"#.utf8)])
            case "/api/v1/media/99/content":
                return MockHTTPResponse(headers: ["Content-Type": "audio/wav"], chunks: [data])
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                XCTFail("播放器测试发出了意外请求")
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        retainNetworkUntilProgressSaved(model: model, service: service, harness: harness)
        await model.activate()
        let ready = expectation(description: "媒体下载并准备就绪")
        let observation = model.audio.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        XCTAssertNil(model.audioErrorMessage)
        XCTAssertTrue(model.audio.isReady)
        return (model, harness)
    }

    private func retainNetworkUntilProgressSaved(model: LessonModel, service: LessonsService,
                                                harness: NetworkTestHarness) {
        // deactivate 会启动异步补存；原先同步 defer 结束就销毁 URLSession，迟到的保存会使宿主崩溃。
        // 异步 teardown 持有同一个 service 和 harness，等待同一保存队列排空后才释放测试网络。
        addTeardownBlock { @MainActor in
            model.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) { }
        }
    }

    func testGeneratedAudioSurvivesServiceDownloadBeforePlayback() async throws {
        let data = try silentAudioData()
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/media/99/content")
            return MockHTTPResponse(headers: ["Content-Type": "audio/wav"], chunks: [data])
        }
        let service = lessonsTestService(harness)
        let url = try await service.downloadMedia(id: "99")
        defer { try? FileManager.default.removeItem(at: url); withExtendedLifetime(harness) { } }
        // 直接验证快照到下载文件再到 AVFoundation 的链路，失败会抛出原始错误，而非等“就绪”超时。
        XCTAssertEqual(try Data(contentsOf: url), data)
        XCTAssertEqual(url.pathExtension, "wav", "标准 MIME 必须能为下载的音频提供文件后缀")
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable, "下载文件后缀：\(url.pathExtension)")
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.01)
    }

    private func silentAudioData() throws -> Data {
        // 使用两秒标准 WAV 验证循环，而不让测试依赖当前系统未注册扩展名的 CAF MIME。
        // 原 audio/x-caf 下载字节完整但落盘无后缀，AVFoundation 会报 -11828；这不是循环逻辑失败。
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData?[0]).initialize(repeating: 0, count: Int(buffer.frameLength))
        // AVAudioFile 是 Objective-C 对象；读取字节快照前必须排空自动释放池，让写入句柄关闭。
        // 只离开 Swift 的 do 作用域不保证底层句柄已经释放，快照可能缺少最终文件头或音频数据。
        try autoreleasepool {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private static let lessonJSON = #"{"id":"10","courseId":"7","title":"循环测试","version":1,"sentences":[{"text":"One","translation":"一","startMs":100,"endMs":500},{"text":"Two","translation":"二","startMs":500,"endMs":900},{"text":"Untimed","translation":"无时间轴","startMs":null,"endMs":null}],"progress":null}"#
}

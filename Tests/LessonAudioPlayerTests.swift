import AVFoundation
import Combine
import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import EnglishLearning

@MainActor
final class LessonAudioPlayerTests: XCTestCase {
    func testChangingRateWhilePausedNeverStartsAudioAndRejectsInvalidRates() {
        let audio = LessonAudioPlayer()
        defer { audio.reset() }
        var playIntents = 0
        audio.onWillPlay = { playIntents += 1 }
        audio.setRate(1.5)
        XCTAssertEqual(audio.rate, 1.5)
        XCTAssertFalse(audio.isPlaying)
        XCTAssertEqual(playIntents, 0, "选择倍速不能触发 TTS 停止或主动开播")
        for invalid in [Float(0), -1, 3, .nan, .infinity] {
            audio.setRate(invalid)
            XCTAssertEqual(audio.rate, 1.5, "非法倍速不能让播放停住或失控")
        }
    }

    func testReadyPlayerRepeatsAndExplicitPauseCancelsNextLoop() async throws {
        let audio = LessonAudioPlayer()
        defer { audio.reset() }
        try await prepareSilentAudio(audio)
        audio.setRate(1.5)
        XCTAssertFalse(audio.isPlaying, "已就绪但暂停的播放器调整倍速也不能开播")
        let repeated = expectation(description: "文件结束后重新定位并播放")
        var playIntents = 0
        audio.onWillPlay = {
            // 首次播放一次；循环依次经过 seek 的开播意图和定位完成后的 play。
            playIntents += 1
            if playIntents == 3 { repeated.fulfill() }
        }
        // 三态顺序为不循环 → 单句 → 整篇，此处验证原有的整篇循环行为。
        audio.cycleLoopMode()
        audio.cycleLoopMode()
        audio.togglePlayback()
        await fulfillment(of: [repeated], timeout: 20)
        XCTAssertEqual(audio.rate, 1.5, "循环后仍保留选择的倍速")
        audio.pause()
        let unexpectedRestart = expectation(description: "主动暂停后不能被结束通知重新开播")
        unexpectedRestart.isInverted = true
        audio.onWillPlay = { unexpectedRestart.fulfill() }
        await fulfillment(of: [unexpectedRestart], timeout: 0.6)
        XCTAssertFalse(audio.isPlaying)
    }

    func testSentencePlaybackEndStillStopsWhenLoopPreferenceIsEnabled() async throws {
        let audio = LessonAudioPlayer()
        defer { audio.reset() }
        try await prepareSilentAudio(audio)
        let stopped = expectation(description: "听写单句终点停止")
        // 忽略播放开始前的 false，只等待真正播放后的停止；不靠固定 sleep 猜测结束时刻。
        let observation = audio.$isPlaying.drop(while: { !$0 }).filter { !$0 }.prefix(1)
            .sink { _ in stopped.fulfill() }
        defer { observation.cancel() }
        // 三态顺序为不循环 → 单句 → 整篇，此处验证原有的整篇循环行为。
        audio.cycleLoopMode()
        audio.cycleLoopMode()
        audio.seek(to: 0, play: true, endMs: 100)
        await fulfillment(of: [stopped], timeout: 20)
        XCTAssertFalse(audio.isPlaying)
        XCTAssertLessThan(audio.positionMs, audio.durationMs, "听写必须在句尾停止，不能播完整段或循环")
    }

    func testSentenceLoopRewindsToNonzeroStartAndPauseCancelsIt() async throws {
        let audio = LessonAudioPlayer()
        defer { audio.reset() }
        try await prepareSilentAudio(audio)
        audio.cycleLoopMode()
        audio.setLoopSentence(LessonSentence(text: "One", translation: "一", startMs: 100, endMs: 300))
        audio.setRate(2)
        let repeated = expectation(description: "实际 AVPlayer 到句末后回到非零句首")
        var sawEnd = false
        var rewinds = 0
        audio.onPositionChange = { position in
            // 必须在句末附近回跳；若错误地播到 500ms 文件末尾，再回到句首也不能算通过。
            XCTAssertLessThanOrEqual(position, 301)
            if position >= 299 { sawEnd = true }
            if sawEnd, position >= 99, position <= 101 {
                sawEnd = false
                rewinds += 1
                if rewinds == 2 { repeated.fulfill() }
            }
        }
        audio.seek(to: 100, play: true, endMs: 300)
        await fulfillment(of: [repeated], timeout: 20)
        XCTAssertEqual(audio.rate, 2)
        audio.pause()
        let unexpectedRestart = expectation(description: "单句循环主动暂停后不得重新开播")
        unexpectedRestart.isInverted = true
        audio.onWillPlay = { unexpectedRestart.fulfill() }
        await fulfillment(of: [unexpectedRestart], timeout: 0.6)
        XCTAssertFalse(audio.isPlaying)
    }

    func testSentenceLoopWithMissingTimelineNeverStartsWholeAudio() async throws {
        let audio = LessonAudioPlayer()
        defer { audio.reset() }
        try await prepareSilentAudio(audio)
        audio.cycleLoopMode()
        audio.setLoopSentence(LessonSentence(text: "Untimed", translation: "无时间轴", startMs: nil, endMs: nil))
        let unexpectedPlayback = expectation(description: "无时间轴不能退回整篇播放")
        unexpectedPlayback.isInverted = true
        let observation = audio.$isPlaying.filter { $0 }.sink { _ in unexpectedPlayback.fulfill() }
        defer { observation.cancel() }
        audio.seek(to: 0, play: true)
        await fulfillment(of: [unexpectedPlayback], timeout: 0.6)
        XCTAssertEqual(audio.loopMode, .sentence, "保留用户偏好，选择有效句后可以继续")
        XCTAssertNil(audio.sentenceLoopRange)
        XCTAssertFalse(audio.isPlaying)
    }

    private func prepareSilentAudio(_ audio: LessonAudioPlayer) async throws {
        // 本地生成半秒静音 CAF，用真实 AVPlayer 验证结束通知；不访问网络、不申请麦克风。
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        var handedToPlayer = false
        defer { if !handedToPlayer { try? FileManager.default.removeItem(at: url) } }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        samples.initialize(repeating: 0, count: Int(buffer.frameLength))
        // 写入句柄在离开作用域时关闭，确保 prepare 读取到完整文件头和时长。
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        // prepare 接管临时文件，必须留到各测试的 audio.reset() 再删除，避免播放时文件消失。
        handedToPlayer = true
        try await audio.prepare(fileURL: url, positionMs: 0)
        let ready = expectation(description: "AVPlayer 准备并完成初始定位")
        let observation = audio.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
        defer { observation.cancel() }
        await fulfillment(of: [ready], timeout: 20)
        XCTAssertTrue(audio.isReady)
    }

    func testRetryPreservesPreferencesButIndependentDictationPlayerKeepsDefaults() {
        // reset 同样用于 prepare 和重试：偏好应留在当前页面，不能污染听写的新播放器。
        let lessonAudio = LessonAudioPlayer()
        lessonAudio.setRate(0.75)
        lessonAudio.cycleLoopMode()
        lessonAudio.reset()
        XCTAssertEqual(lessonAudio.rate, 0.75)
        XCTAssertEqual(lessonAudio.loopMode, .sentence)
        XCTAssertNil(lessonAudio.sentenceLoopRange, "reset 保留模式但不能保留旧媒体的句子区间")
        XCTAssertFalse(lessonAudio.isPlaying)
        let dictationAudio = LessonAudioPlayer()
        XCTAssertEqual(dictationAudio.rate, 1)
        XCTAssertEqual(dictationAudio.loopMode, .off)
        lessonAudio.cycleLoopMode()
        XCTAssertEqual(lessonAudio.loopMode, .lesson)
        lessonAudio.cycleLoopMode()
        XCTAssertEqual(lessonAudio.loopMode, .off)
    }

    /// 回归测试（根因 1A）：
    /// 同句内连续推进 `LessonModel.updatePlaybackPosition`（模拟 250ms 音频播放 tick）时，
    /// `model.positionMs` 正常更新，但 `LessonModel.objectWillChange` 触发次数必须严格为 0，
    /// 只有跨句改变 `currentSentenceIndex` / `highlightedSentenceIndex` 时才触发 SwiftUI 重绘。
    func testUpdatingPlaybackPositionWithinSameSentenceDoesNotTriggerLessonModelRedraw() async throws {
        let lessonJSON = """
        {"id":"10","courseId":"7","title":"Thirteen Equals One","version":1,"sentences":[
          {"text":"Our vicar is always raising money.","translation":"我们的牧师总在募捐。","startMs":0,"endMs":3000},
          {"text":"He has never managed to get enough.","translation":"他从未筹到足够的钱。","startMs":3000,"endMs":6000}
        ],"progress":{"contentVersion":1,"sentenceIndex":0,"positionMs":0,"completed":false}}
        """
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(lessonJSON.utf8)])
            case "/api/v1/lessons/10/media":
                return MockHTTPResponse(statusCode: 204)
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        await model.activate()
        XCTAssertEqual(model.currentSentenceIndex, 0)
        XCTAssertEqual(model.highlightedSentenceIndex, 0)

        var objectWillChangeCount = 0
        let cancellable = model.objectWillChange.sink { _ in
            objectWillChangeCount += 1
        }
        defer { cancellable.cancel() }

        // 模拟同一句（0...3000ms）内每 250ms 连续推进 10 次位置。
        for ms in stride(from: 250, through: 2_500, by: 250) {
            model.updatePlaybackPosition(ms)
            XCTAssertEqual(model.positionMs, ms)
        }
        XCTAssertEqual(objectWillChangeCount, 0, "同句内更新 positionMs 不应触发 LessonModel.objectWillChange")

        // 跨入第 2 句（3000...6000ms）时，currentSentenceIndex 与 highlightedSentenceIndex 变化，应正常触发重绘。
        model.updatePlaybackPosition(3_250)
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.highlightedSentenceIndex, 1)
        XCTAssertGreaterThan(objectWillChangeCount, 0, "跨句切换高亮时必须触发视图刷新")

        // 在第 2 句内继续推进，objectWillChange 计数不再增加。
        let countAfterCrossSentence = objectWillChangeCount
        model.updatePlaybackPosition(3_500)
        model.updatePlaybackPosition(4_000)
        XCTAssertEqual(model.positionMs, 4_000)
        XCTAssertEqual(objectWillChangeCount, countAfterCrossSentence)

        // 退出测试前先停用模型并排空进度保存队列，防止节流任务在 NetworkTestHarness 释放后访问已失效的 URLSession。
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    /// 回归测试（问题一端到端状态机）：
    /// 模拟课文播放中点击「听写」（`suspend()` -> `deactivate()` -> `prepareDictationModel` -> `DictationPlaybackModel.load()`），
    /// 验证交接干净无阻塞、草稿跨往返保留，且版本变化或新登录会话自动隔离旧草稿。
    func testLessonToDictationHandoffPreservesDraftAcrossRoundTripsAndIsolatesSessions() async throws {
        let lessonJSON = """
        {"id":"10","courseId":"7","title":"Thirteen Equals One","version":2,"sentences":[
          {"text":"Hello, world!","translation":"你好，世界！","startMs":0,"endMs":1000},
          {"text":"Good morning.","translation":"早上好。","startMs":1000,"endMs":2000}
        ],"progress":{"contentVersion":2,"sentenceIndex":1,"positionMs":1200,"completed":false}}
        """
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(lessonJSON.utf8)])
            case "/api/v1/lessons/10/media":
                return MockHTTPResponse(statusCode: 204)
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = lessonsTestService(harness)
        let lessonModel = LessonModel(lessonId: "10", service: service)
        await lessonModel.activate()
        let lesson = try XCTUnwrap(lessonModel.lesson)
        XCTAssertEqual(lessonModel.currentSentenceIndex, 1)

        // 1. 模拟课文播放中点击顶栏「听写」：准备听写模型 -> 暂停课文 -> 失活离页。
        let firstDictation = service.prepareDictationModel(
            lesson: lesson,
            explicitSentenceIndex: nil,
            currentSentenceIndex: lessonModel.currentSentenceIndex
        )
        XCTAssertEqual(firstDictation.sentenceIndex, 1, "顶栏进入听写应自动对齐当前阅读句")
        lessonModel.suspend()
        lessonModel.deactivate()
        XCTAssertFalse(lessonModel.isActive)
        XCTAssertFalse(lessonModel.audio.isPlaying)

        // 2. 听写页挂载播放模型并写入作答草稿。
        let reading = TTSReadingModel(status: { true }, prepare: { _, _, _, _ in
            // 仅验证能力检查与播放模型状态，不依赖真实音频硬件。
            DummyDictationPlaybackGroup()
        })
        let playback = DictationPlaybackModel(lesson: lesson, service: service, reading: reading)
        await playback.load()
        XCTAssertTrue(playback.hasLoaded)
        firstDictation.updateAnswer("Good morn")
        playback.deactivate()

        // 3. 返回课文再次从顶栏打开听写：应命中缓存的同一实例并保留未提交草稿。
        let cached = service.dictationModel(lessonId: lesson.id, version: lesson.version)
        XCTAssertTrue(cached === firstDictation)
        let secondDictation = service.prepareDictationModel(
            lesson: lesson,
            explicitSentenceIndex: nil,
            currentSentenceIndex: 0
        )
        XCTAssertTrue(secondDictation === firstDictation, "同课文同版本往返应复用同一 DictationModel")
        XCTAssertEqual(secondDictation.sentenceIndex, 1, "已有草稿时不应被课文当前句覆盖")
        XCTAssertEqual(secondDictation.answer, "Good morn")

        // 4. 新建另一个登录会话的 LessonsService 不得共享上一账号的听写草稿。
        let anotherSessionService = lessonsTestService(harness)
        XCTAssertNil(anotherSessionService.dictationModel(lessonId: lesson.id, version: lesson.version))

        // 退出测试前排空进度保存队列，避免节流定时器在 harness 释放后访问已失效的 URLSession。
        await service.progressSaver(lessonId: "10").flush()
    }

    /// 回归测试：新开课文（positionMs == 0）就绪时跳过高开销的零容差初始 seek；
    /// 恢复非零历史进度（如 positionMs == 200）仍走精确 seek，不丢精准定位。
    func testZeroPositionSkipsRedundantInitialSeekWhileNonzeroPositionSeeksPrecisely() async throws {
        let zeroAudio = LessonAudioPlayer()
        defer { zeroAudio.reset() }
        try await prepareSilentAudio(zeroAudio)
        XCTAssertTrue(zeroAudio.isReady)
        XCTAssertEqual(zeroAudio.positionMs, 0)
        XCTAssertEqual(zeroAudio.initialZeroSeekSkippedCount, 1, "0ms 初始就绪应跳过无意义的零容差 seek")

        let nonzeroAudio = LessonAudioPlayer()
        defer { nonzeroAudio.reset() }
        let url = try makeSilentCAFFile()
        try await nonzeroAudio.prepare(fileURL: url, positionMs: 200)
        let ready = expectation(description: "非零初始位置精确 seek 就绪")
        let obs = nonzeroAudio.$isReady.filter { $0 }.prefix(1).sink { _ in ready.fulfill() }
        defer { obs.cancel() }
        await fulfillment(of: [ready], timeout: 20)
        XCTAssertTrue(nonzeroAudio.isReady)
        XCTAssertEqual(nonzeroAudio.initialZeroSeekSkippedCount, 0, "非零恢复位置不能跳过精确 seek")
        XCTAssertEqual(Double(nonzeroAudio.positionMs), 200, accuracy: 20)
    }

    /// 回归测试：验证 `LessonModel.activate()` 并行发出 `GET /lessons/{id}` 与 `GET /lessons/{id}/media`，
    /// 即使正文请求被挂起，媒体请求也已并行发出；且正文返回非零历史进度（positionMs = 1500）后，
    /// 播放器准确恢复到目标位置、单句循环范围与句末边界不丢。
    func testActivateFetchesLessonAndMediaInParallelAndRestoresNonzeroProgress() async throws {
        let wavData = try makeSilentWAVData(seconds: 2)
        let mimeType = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let lessonJSON = """
        {"id":"10","courseId":"7","title":"Parallel Load","version":1,"sentences":[
          {"text":"First sentence.","translation":"第一句。","startMs":0,"endMs":1000},
          {"text":"Second sentence.","translation":"第二句。","startMs":1000,"endMs":1800}
        ],"progress":{"contentVersion":1,"sentenceIndex":1,"positionMs":1500,"completed":false}}
        """
        let mediaJSON = """
        {"id":"99","lessonId":"10","originalName":"lesson.wav","contentType":"\(mimeType)","sizeBytes":\(wavData.count)}
        """

        let lessonStarted = expectation(description: "正文 GET 请求已发出")
        let mediaArrivedWhileLessonBlocked = expectation(description: "正文尚未返回前，媒体 GET 已并行到达")
        // 使用线程安全盒持有非阻塞放行闭包，绝不在 MockURLProtocol.startLoading() 内同步 wait 阻塞 CFNetwork 串行队列。
        final class DeferredReleaseBox: @unchecked Sendable {
            private let lock = NSLock()
            private var deliver: (@Sendable () -> Void)?
            private var released = false

            func register(_ callback: @escaping @Sendable () -> Void) {
                lock.lock()
                if released {
                    lock.unlock()
                    callback()
                    return
                }
                deliver = callback
                lock.unlock()
            }

            func release() {
                lock.lock()
                released = true
                let callback = deliver
                deliver = nil
                lock.unlock()
                callback?()
            }
        }
        let lessonRelease = DeferredReleaseBox()

        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                lessonStarted.fulfill()
                // 非阻塞挂起正文响应：释放 CFNetwork URLProtocol 队列，让并行媒体 GET 立刻进入处理；
                // 等媒体请求到达后再由主线程放行交付正文 JSON，结构性证明两者真正并行。
                return MockHTTPResponse(
                    chunks: [Data(lessonJSON.utf8)],
                    onStartDefer: { deliver in
                        lessonRelease.register(deliver)
                    }
                )
            case "/api/v1/lessons/10/media":
                mediaArrivedWhileLessonBlocked.fulfill()
                return MockHTTPResponse(chunks: [Data(mediaJSON.utf8)])
            case "/api/v1/media/99/content":
                return MockHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": mimeType, "Content-Length": "\(wavData.count)", "Accept-Ranges": "bytes"],
                    chunks: [wavData]
                )
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        defer {
            lessonRelease.release()
            withExtendedLifetime(harness) {}
        }

        let service = lessonsTestService(harness)
        let model = LessonModel(lessonId: "10", service: service)
        model.audio.setLoopMode(.sentence)
        defer { model.deactivate() }

        // 先订阅再激活：不论正文和音频谁先返回，都要看到同一时刻“已就绪且位置正确”。
        // 初次就绪可能还在 0ms，不能只等 isReady，也不能只看正文里保存的进度。
        let restored = expectation(description: "播放器就绪并恢复到 1500ms")
        let obs = model.audio.$isReady.combineLatest(model.audio.$positionMs)
            .filter { $0.0 && (1_470...1_530).contains($0.1) }
            .prefix(1)
            .sink { _ in restored.fulfill() }
        defer { obs.cancel() }

        let activateTask = Task { await model.activate(autoNext: false) }
        // 正文响应尚未放行前，媒体请求必须已经并行到达并触发 mediaArrivedWhileLessonBlocked。
        await fulfillment(of: [lessonStarted, mediaArrivedWhileLessonBlocked], timeout: 3)
        lessonRelease.release()
        await activateTask.value

        // activate() 等待音频准备任务，但 AVPlayer 的精确 seek 回调可能更晚才到。
        // 满载模拟器上这条用例曾耗时 57 秒。60 秒仅作防挂上限，收到事件就立即继续。
        await fulfillment(of: [restored], timeout: 60)
        XCTAssertTrue(model.audio.isReady)
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(Double(model.audio.positionMs), 1_500, accuracy: 30)
        XCTAssertEqual(model.audio.sentenceLoopRange?.startMs, 1_000)
        XCTAssertEqual(model.audio.sentenceLoopRange?.endMs, 1_800)

        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    /// 回归测试：TTS 能力按需查询——有原音频课文不触发 `/api/v1/tts/status`，
    /// 仅在服务端明确返回 204 或 JSON `null` 确认无原音频后才查询 TTS 能力。
    func testTTSCapabilityIsRequestedOnlyWhenConfirmedNoOriginalAudio() async throws {
        let wavData = try makeSilentWAVData(seconds: 1)
        let mimeType = try XCTUnwrap(UTType.wav.preferredMIMEType)
        let lessonJSON = """
        {"id":"10","courseId":"7","title":"TTS Demand","version":1,"sentences":[
          {"text":"Hello.","translation":"你好。","startMs":0,"endMs":500}
        ],"progress":null}
        """
        let mediaJSON = """
        {"id":"99","lessonId":"10","originalName":"lesson.wav","contentType":"\(mimeType)","sizeBytes":\(wavData.count)}
        """

        // 1. 有原音频课文：shouldRefreshTTSCapability 为 false，不触发 /api/v1/tts/status。
        let harnessWithMedia = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(lessonJSON.utf8)])
            case "/api/v1/lessons/10/media":
                return MockHTTPResponse(chunks: [Data(mediaJSON.utf8)])
            case "/api/v1/media/99/content":
                return MockHTTPResponse(
                    statusCode: 200,
                    headers: ["Content-Type": mimeType, "Content-Length": "\(wavData.count)"],
                    chunks: [wavData]
                )
            case "/api/v1/tts/status":
                XCTFail("有原音频的课文不应触发 /api/v1/tts/status")
                return MockHTTPResponse(chunks: [Data(#"{"configured":true}"#.utf8)])
            case "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let serviceWithMedia = lessonsTestService(harnessWithMedia)
        let modelWithMedia = LessonModel(lessonId: "10", service: serviceWithMedia)
        await modelWithMedia.activate()
        XCTAssertFalse(modelWithMedia.shouldRefreshTTSCapability)
        await modelWithMedia.refreshTTSCapabilityIfNeeded()
        XCTAssertEqual(harnessWithMedia.requests.filter { $0.url?.path == "/api/v1/tts/status" }.count, 0)
        modelWithMedia.deactivate()
        await serviceWithMedia.progressSaver(lessonId: "10").flush()

        // 2. 确认无原音频（204 与 JSON null）：正常触发 1 次 /api/v1/tts/status。
        for noMediaResponse in [MockHTTPResponse(statusCode: 204), MockHTTPResponse(chunks: [Data("null".utf8)])] {
            let harnessNoMedia = try NetworkTestHarness { request in
                switch request.url?.path {
                case "/api/v1/lessons/10":
                    return MockHTTPResponse(chunks: [Data(lessonJSON.utf8)])
                case "/api/v1/lessons/10/media":
                    return noMediaResponse
                case "/api/v1/tts/status":
                    return MockHTTPResponse(chunks: [Data(#"{"configured":true}"#.utf8)])
                case "/api/v1/me/lessons/10/progress":
                    return MockHTTPResponse(statusCode: 204)
                default:
                    return MockHTTPResponse(statusCode: 404)
                }
            }
            let serviceNoMedia = lessonsTestService(harnessNoMedia)
            let modelNoMedia = LessonModel(lessonId: "10", service: serviceNoMedia)
            await modelNoMedia.activate()
            XCTAssertTrue(modelNoMedia.shouldRefreshTTSCapability)
            await modelNoMedia.refreshTTSCapabilityIfNeeded()
            XCTAssertEqual(harnessNoMedia.requests.filter { $0.url?.path == "/api/v1/tts/status" }.count, 1)
            XCTAssertTrue(modelNoMedia.reading.configured)
            modelNoMedia.deactivate()
            await serviceNoMedia.progressSaver(lessonId: "10").flush()
        }
    }

    private func makeSilentCAFFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData?[0]).initialize(repeating: 0, count: Int(buffer.frameLength))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return url
    }

    private func makeSilentWAVData(seconds: Int) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let frameCount = AVAudioFrameCount(44_100 * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        try XCTUnwrap(buffer.floatChannelData?[0]).initialize(repeating: 0, count: Int(frameCount))
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }
}

@MainActor
private final class DummyDictationPlaybackGroup: TTSPlaybackGroup {
    func play() {}
    func dispose() {}
}

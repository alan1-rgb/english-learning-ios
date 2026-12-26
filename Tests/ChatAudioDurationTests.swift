import AVFoundation
import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 时长请求走真实鉴权下载，除 AVURLAsset 集成用例外注入读取器以精确控制取消时序。
/// 所有音频均是测试内生成的静音文件，不访问线上媒体，也不申请麦克风权限。
@MainActor
final class ChatAudioDurationTests: XCTestCase {
    func testDurationUsesAuthenticatedDownloadCachesNumberAndDeletesFileWithoutPlayback() async throws {
        let bytes = try silentAudio()
        let harness = try mediaHarness(bytes)
        var downloadedURL: URL?
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     readAudioDuration: { url in
            downloadedURL = url
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            return 1_234
        })
        defer { model.deactivate() }
        XCTAssertNil(model.audioDurationMs["audio-1"])
        await model.loadAudioDuration(id: "audio-1")
        await model.loadAudioDuration(id: "audio-1")
        XCTAssertEqual(model.audioDurationMs["audio-1"], 1_234)
        XCTAssertEqual(harness.requests.count, 1, "重复显示相同音频时不应重新下载")
        let url = try XCTUnwrap(downloadedURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertNil(model.selectedAudioId)
        XCTAssertFalse(model.isLoadingAudio)
        XCTAssertFalse(model.audio.isReady)
        XCTAssertFalse(model.audio.isPlaying)
        XCTAssertFalse(model.reading.isReading)
    }

    func testDefaultAssetReaderExtractsActualDurationWithoutPreparingPlayer() async throws {
        let harness = try mediaHarness(silentAudio())
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        defer { model.deactivate() }
        await model.loadAudioDuration(id: "audio-1")
        XCTAssertEqual(Double(try XCTUnwrap(model.audioDurationMs["audio-1"])), 500, accuracy: 1)
        XCTAssertFalse(model.audio.isReady, "只读媒体时长不应准备播放器或选择历史行")
        XCTAssertNil(model.selectedAudioId)
    }

    func testConcurrentRowsShareOneDownloadAndOnlyCacheAfterCompletion() async throws {
        let entered = expectation(description: "时长读取等待测试放行")
        let gate = AudioDurationGate(entered: entered)
        let harness = try mediaHarness(silentAudio())
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     readAudioDuration: { _ in await gate.wait() })
        defer { model.deactivate() }
        let first = Task { await model.loadAudioDuration(id: "audio-1") }
        await fulfillment(of: [entered], timeout: 2)
        let second = Task { await model.loadAudioDuration(id: "audio-1") }
        // 让第二个行任务进入 loadAudioDuration；不通过真实时钟猜测请求耗时。
        await Task.yield()
        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertNil(model.audioDurationMs["audio-1"])
        gate.resolve(987)
        await first.value
        await second.value
        XCTAssertEqual(model.audioDurationMs["audio-1"], 987)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testFailedOrInvalidDurationDoesNotInventZeroAndCanRetry() async throws {
        let harness = try mediaHarness(silentAudio())
        var attempts = 0
        var files: [URL] = []
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     readAudioDuration: { url in
            files.append(url)
            attempts += 1
            if attempts == 1 { throw APIError.invalidResponse }
            return attempts == 2 ? 0 : 500
        })
        defer { model.deactivate() }
        for _ in 0..<2 {
            await model.loadAudioDuration(id: "audio-1")
            XCTAssertNil(model.audioDurationMs["audio-1"], "失败与无效时长必须保持未知，不能伪造零秒")
            XCTAssertNil(model.audioErrorMessage, "辅助元数据失败不覆盖正式播放错误")
        }
        await model.loadAudioDuration(id: "audio-1")
        XCTAssertEqual(model.audioDurationMs["audio-1"], 500)
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertTrue(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testDeactivateRejectsLateDurationAndStillRemovesTemporaryFile() async throws {
        let entered = expectation(description: "旧时长读取挂起")
        let gate = AudioDurationGate(entered: entered)
        let harness = try mediaHarness(silentAudio())
        var downloadedURL: URL?
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     readAudioDuration: { url in
            downloadedURL = url
            // 故意忽略任务取消，模拟 AVFoundation 的旧读取在离页后才返回。
            return await gate.wait()
        })
        let loading = Task { await model.loadAudioDuration(id: "audio-1") }
        await fulfillment(of: [entered], timeout: 2)
        let url = try XCTUnwrap(downloadedURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        model.deactivate()
        gate.resolve(500)
        await loading.value
        XCTAssertNil(model.audioDurationMs["audio-1"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertFalse(model.audio.isPlaying)
    }

    func testActualPlaybackSeedsDurationCacheForLaterHistoryRendering() async throws {
        let harness = try mediaHarness(silentAudio())
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        defer { model.deactivate() }
        // 订阅时和 toggleAudio 清理旧播放时都会收到 false。先等到本次加载开始（true），
        // 再接收第一个 false，避免把初始空闲状态当作下载和播放器准备已经结束。
        let finished = expectation(description: "正式播放的音频加载已结束")
        let observation = model.$isLoadingAudio.drop(while: { !$0 }).filter { !$0 }.prefix(1)
            .sink { _ in finished.fulfill() }
        defer { observation.cancel() }
        model.toggleAudio(id: "audio-1")
        // 状态切换就立即继续；上限只用于防止 AVFoundation 冷启动或加载任务卡住时无限等待。
        await fulfillment(of: [finished], timeout: 30)

        // 加载结束前，成功路径会写入时长，失败路径会记录错误。先检查两者，再停止播放，
        // 否则 stopAudio 会清除错误，而历史行的补下载可能掩盖正式播放没有写入缓存的问题。
        XCTAssertNil(model.audioErrorMessage)
        let playbackDuration = try XCTUnwrap(model.audioDurationMs["audio-1"], "正式播放应写入时长缓存")
        XCTAssertEqual(Double(playbackDuration), 500, accuracy: 1)
        model.stopAudio()
        await model.loadAudioDuration(id: "audio-1")
        XCTAssertEqual(model.audioDurationMs["audio-1"], playbackDuration, "历史行应复用正式播放写入的时长")
        XCTAssertEqual(harness.requests.count, 1, "已正式播放的音频不应再次下载以读取时长")
    }

    private func mediaHarness(_ bytes: Data) throws -> NetworkTestHarness {
        try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/media/audio-1/content")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            return MockHTTPResponse(headers: ["Content-Type": "audio/wav"], chunks: [bytes])
        }
    }

    private func silentAudio() throws -> Data {
        // 鉴权下载依靠 MIME 映射补扩展名；使用标准 WAV 与 audio/wav 成对提供夹具，
        // 保证下载后的本地文件仍能由 AVFoundation 按音频格式读取，不依赖 CAF 的 MIME 别名。
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22_050))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        samples.initialize(repeating: 0, count: Int(buffer.frameLength))
        // 先释放写文件句柄，随后下载夹具才能拿到含完整媒体头的半秒音频。
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }
}

/// 手动 continuation 让离页与响应先后完全可控；无需 sleep，也不依赖设备性能。
@MainActor
private final class AudioDurationGate {
    private let entered: XCTestExpectation
    private var continuation: CheckedContinuation<Int, Never>?

    init(entered: XCTestExpectation) { self.entered = entered }

    func wait() async -> Int {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
    }

    func resolve(_ duration: Int) {
        continuation?.resume(returning: duration)
        continuation = nil
    }
}

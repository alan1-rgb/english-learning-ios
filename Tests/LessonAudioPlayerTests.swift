import AVFoundation
import Combine
import Foundation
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
        audio.toggleLooping()
        audio.togglePlayback()
        await fulfillment(of: [repeated], timeout: 5)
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
        audio.toggleLooping()
        audio.seek(to: 0, play: true, endMs: 100)
        await fulfillment(of: [stopped], timeout: 5)
        XCTAssertFalse(audio.isPlaying)
        XCTAssertLessThan(audio.positionMs, audio.durationMs, "听写必须在句尾停止，不能播完整段或循环")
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
        await fulfillment(of: [ready], timeout: 5)
        XCTAssertTrue(audio.isReady)
    }

    func testRetryPreservesPreferencesButIndependentDictationPlayerKeepsDefaults() {
        // reset 同样用于 prepare 和重试：偏好应留在当前页面，不能污染听写的新播放器。
        let lessonAudio = LessonAudioPlayer()
        lessonAudio.setRate(0.75)
        lessonAudio.toggleLooping()
        lessonAudio.reset()
        XCTAssertEqual(lessonAudio.rate, 0.75)
        XCTAssertTrue(lessonAudio.isLooping)
        XCTAssertFalse(lessonAudio.isPlaying)
        let dictationAudio = LessonAudioPlayer()
        XCTAssertEqual(dictationAudio.rate, 1)
        XCTAssertFalse(dictationAudio.isLooping)
        lessonAudio.toggleLooping()
        XCTAssertFalse(lessonAudio.isLooping)
    }
}

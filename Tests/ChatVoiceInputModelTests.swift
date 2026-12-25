import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class ChatVoiceInputModelTests: XCTestCase {
    func testPermissionDeniedAndStartFailureNeverUpload() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        recorder.permission = false
        await model.beginPress()?.value
        XCTAssertTrue(model.permissionDenied)
        XCTAssertFalse(model.isHolding)
        XCTAssertEqual(recorder.starts, 0)
        recorder.permission = true
        recorder.startFails = true
        await model.beginPress()?.value
        XCTAssertFalse(model.permissionDenied)
        XCTAssertEqual(model.phase, .failed)
        XCTAssertNil(model.file)
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testReleaseWhilePermissionPendingCannotStartLateRecording() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let gate = ChatVoiceTestGate<Bool>()
        recorder.permissionHandler = { await gate.wait() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        let operation = model.beginPress()
        await fulfillment(of: [gate.entered], timeout: 2)
        XCTAssertEqual(model.phase, .permission)
        XCTAssertNil(model.beginPress(), "权限期间不能重复申请")
        model.endPress()
        gate.resolve(true)
        await operation?.value
        XCTAssertEqual(recorder.starts, 0)
        XCTAssertFalse(model.isHolding)
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testCancelZoneShortPressAndSystemCancelDeleteWithoutUpload() async throws {
        for action in ["cancel", "short", "system"] {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            await model.beginPress()?.value
            let url = try XCTUnwrap(recorder.lastURL)
            recorder.tick(action == "short" ? 0.999 : 1.5)
            if action == "cancel" { model.move(x: 0, y: -40, width: 200) }
            if action == "system" { model.cancelHold() } else { await model.endPress()?.value }
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertNil(model.file)
            XCTAssertTrue(service.calls.isEmpty)
            XCTAssertEqual(recorder.stops, 1)
            XCTAssertNil(model.endPress())
        }
    }

    func testTextGestureOnlyFillsDraftAndDeletesSuccessfulLocalFile() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        model.usesVoice = true
        var draft: String?
        model.onText = { draft = $0 }
        model.onVoice = { _, _, _ in XCTFail("转文字不能创建回合"); return false }
        await model.beginPress()?.value
        recorder.tick()
        let url = try XCTUnwrap(recorder.lastURL)
        model.move(x: 200, y: -40, width: 200)
        await model.endPress()?.value
        // 新流程先停留在确认页；只有编辑按钮才能回填键盘草稿。
        XCTAssertNil(draft)
        XCTAssertEqual(model.phase, .confirming)
        model.editConfirmedText()
        XCTAssertEqual(draft, "I like coffee.")
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertEqual(service.calls.first?.1, .text)
        XCTAssertEqual(service.calls.first?.2, recorder.bytes)
        XCTAssertFalse(model.usesVoice)
        XCTAssertNil(model.file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testVoiceHandsOffOriginalFileAndOnlyFinalTranscript() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        var owned: ChatRecordingFile?
        var text: String?
        model.onVoice = { value, file, result in
            text = value
            owned = file
            XCTAssertEqual(result.pronunciationIssues.count, 1)
            return true
        }
        await model.beginPress()?.value
        recorder.tick()
        let url = try XCTUnwrap(recorder.lastURL)
        await model.endPress()?.value
        XCTAssertEqual(text, "I like coffee.")
        XCTAssertEqual(service.calls.first?.1, .voice)
        XCTAssertEqual(owned?.audioID, chatVoiceAudioID)
        XCTAssertEqual(owned?.durationMs, 1_500)
        XCTAssertNil(model.file)
        XCTAssertEqual(try Data(contentsOf: url), recorder.bytes)
        owned = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "最后一个所有者释放时才删除文件")
    }

    func testNetworkAndBusinessFailureKeepFileAndRetrySameMode() async throws {
        for businessFailure in [false, true] {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            service.handler = {
                if businessFailure { return try chatTranscriptionValue(status: "UNAVAILABLE", text: nil) }
                throw APIError.network(URLError(.notConnectedToInternet))
            }
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            await model.beginPress()?.value
            recorder.tick()
            model.move(x: 200, y: -80, width: 200)
            let url = try XCTUnwrap(recorder.lastURL)
            await model.endPress()?.value
            XCTAssertEqual(model.phase, .failed)
            XCTAssertEqual(try Data(contentsOf: url), recorder.bytes)
            XCTAssertTrue(model.canRetry)
            XCTAssertNil(model.beginPress(), "失败文件不能被新录音无提示覆盖")
            service.handler = nil
            var text: String?
            model.onText = { text = $0 }
            await model.retry()?.value
            XCTAssertNil(text, "重试识别也必须等待明确编辑或确认")
            model.editConfirmedText()
            XCTAssertEqual(text, "I like coffee.")
            XCTAssertEqual(service.calls.map { $0.1 }, [.text, .text])
            XCTAssertEqual(service.calls.map { $0.0 }, [url, url])
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    func testSuspendCancelsLateTranscriptionAndRetainsFileForRetry() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let gate = ChatVoiceTestGate<ChatTranscription>()
        service.handler = { await gate.wait() }
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        var deliveries = 0
        model.onVoice = { _, _, _ in deliveries += 1; return true }
        await model.beginPress()?.value
        recorder.tick()
        let url = try XCTUnwrap(recorder.lastURL)
        let task = model.endPress()
        await fulfillment(of: [gate.entered], timeout: 2)
        XCTAssertNil(model.retry())
        XCTAssertNil(model.beginPress())
        model.suspend()
        gate.resolve(try chatTranscriptionValue())
        await task?.value
        XCTAssertEqual(deliveries, 0)
        XCTAssertEqual(model.phase, .failed)
        XCTAssertEqual(try Data(contentsOf: url), recorder.bytes)
        service.handler = nil
        await model.retry()?.value
        XCTAssertEqual(deliveries, 1)
        XCTAssertNil(model.file)
    }

    func testInterruptionSavesWithoutSendingAndDiscardCleansFile() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        await model.beginPress()?.value
        recorder.tick()
        let url = try XCTUnwrap(recorder.lastURL)
        recorder.onFailure?("来电中断")
        XCTAssertEqual(model.phase, .failed)
        XCTAssertNotNil(model.file)
        XCTAssertFalse(model.isHolding)
        XCTAssertTrue(service.calls.isEmpty)
        XCTAssertNil(model.endPress())
        model.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(model.canRecord)
    }

    func testStopFailureDeletesInvalidRecordingAndCannotRetry() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        await model.beginPress()?.value
        recorder.tick()
        recorder.stopFails = true
        let url = try XCTUnwrap(recorder.lastURL)
        await model.endPress()?.value
        XCTAssertEqual(model.phase, .failed)
        XCTAssertFalse(model.canRetry)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(service.calls.isEmpty)
    }

    func testTimeoutForcesVoiceOnceAndIgnoresLateMeterOrRelease() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let delivered = expectation(description: "到上限后发送一次")
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        var count = 0
        model.onVoice = { _, _, _ in count += 1; delivered.fulfill(); return true }
        await model.beginPress()?.value
        model.move(x: 0, y: -100, width: 200)
        recorder.tick(.nan, .infinity)
        XCTAssertEqual(model.durationMs, 0)
        XCTAssertEqual(model.levels.last, 0)
        recorder.tick(120, 1)
        recorder.tick(121, 1)
        XCTAssertNil(model.endPress())
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertEqual(service.calls.first?.1, .voice)
        XCTAssertEqual(recorder.stops, 1)
    }

    func testReleaseUsesHardwareDurationInsteadOfStaleMeterTick() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        var deliveredDuration: Int?
        model.onVoice = { _, file, _ in deliveredDuration = file.durationMs; return true }
        await model.beginPress()?.value
        recorder.tick(0.99)
        recorder.currentDuration = 1.05
        await model.endPress()?.value
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertEqual(deliveredDuration, 1_050)
        XCTAssertEqual(model.phase, .idle)
    }

    func testLivePreviewNeverSendsAndFinalServerTextRemainsAuthoritative() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        var draft: String?
        model.onText = { draft = $0 }
        model.onVoice = { _, _, _ in XCTFail("文字预览不能触发语音发送"); return false }
        await model.beginPress()?.value
        recorder.tick()
        model.move(x: 200, y: -60, width: 200)
        recorder.onPreview?("I like local preview", nil)
        XCTAssertEqual(model.livePreview, "I like local preview")
        XCTAssertNil(model.livePreviewMessage)
        XCTAssertNil(draft)
        XCTAssertTrue(service.calls.isEmpty)
        let oldCallback = recorder.onPreview
        await model.endPress()?.value
        XCTAssertNil(draft, "服务器完成也不能跳过确认页")
        XCTAssertEqual(model.confirmationText, "I like coffee.")
        model.editConfirmedText()
        XCTAssertEqual(draft, "I like coffee.", "可编辑草稿继续使用服务端完整转写，不能用本地临时结果替换")
        XCTAssertEqual(model.livePreview, "")
        oldCallback?("迟到结果", nil)
        XCTAssertEqual(model.livePreview, "")
        XCTAssertEqual(service.calls.first?.1, .text)
    }

    func testCancelledPreviewCannotContaminateNextRecordingOrSurviveInterruption() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        await model.beginPress()?.value
        let firstCallback = recorder.onPreview
        firstCallback?("first recording", nil)
        model.cancelHold()
        XCTAssertTrue(model.livePreview.isEmpty)
        await model.beginPress()?.value
        recorder.tick()
        firstCallback?("old recognition arrived late", nil)
        XCTAssertTrue(model.livePreview.isEmpty, "旧识别回调即使持有闭包，也必须被代次检查挡住")
        recorder.onPreview?("second recording", nil)
        XCTAssertEqual(model.livePreview, "second recording")
        model.suspend()
        XCTAssertTrue(model.livePreview.isEmpty)
        XCTAssertNil(model.livePreviewMessage)
        XCTAssertNotNil(model.file)
        XCTAssertTrue(service.calls.isEmpty)
        model.discard()
    }

    func testUnavailableLocalPreviewStillAllowsServerTextDraft() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        var draft: String?
        model.onText = { draft = $0 }
        await model.beginPress()?.value
        recorder.onPreview?("", "未开启本机语音识别，松开后仍可识别文字。")
        XCTAssertEqual(model.phase, .recording)
        XCTAssertFalse(model.permissionDenied, "识别权限失败不能冒充麦克风权限失败")
        XCTAssertNotNil(model.livePreviewMessage)
        recorder.tick()
        model.move(x: 200, y: -60, width: 200)
        await model.endPress()?.value
        // 新流程先停留在确认页；只有编辑按钮才能回填键盘草稿。
        XCTAssertNil(draft)
        XCTAssertEqual(model.phase, .confirming)
        model.editConfirmedText()
        XCTAssertEqual(draft, "I like coffee.")
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertNil(model.livePreviewMessage)
    }

    func testFailedHandoffRetriesCachedResultWithoutUploadingAgain() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let service = ChatVoiceTestService()
        let model = ChatVoiceInputModel(recorder: recorder, service: service)
        model.onVoice = { _, _, _ in false }
        await model.beginPress()?.value
        recorder.tick()
        await model.endPress()?.value
        XCTAssertEqual(model.phase, .failed)
        model.onVoice = { _, _, _ in true }
        await model.retry()?.value
        XCTAssertEqual(service.calls.count, 1)
        XCTAssertEqual(model.phase, .idle)
    }

    func testLockedRecordingIgnoresFingerReleaseAndSupportsExplicitSendTranscribeAndCancel() async throws {
        // 1. 上滑锁定后松手不结束，点击显式发送成功提交
        do {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            var delivered: String?
            model.onVoice = { text, _, _ in delivered = text; return true }
            await model.beginPress()?.value
            recorder.tick(0.5, 0.8)
            // 验证 EMA 平滑电平同步更新且符合 0.35/0.65 公式
            XCTAssertEqual(model.smoothedLevels.last ?? 0, 0.8 * 0.65, accuracy: 0.001)
            model.move(x: 100, y: -70, width: 200, dx: 0, dy: -70)
            XCTAssertTrue(model.isLocked)
            // 锁定后手指松开不应结束录音
            XCTAssertNil(model.endPress())
            XCTAssertEqual(model.phase, .recording)
            XCTAssertEqual(recorder.stops, 0)
            // 满 1 秒后点击显式停止并发送
            recorder.tick(1.5, 0.4)
            await model.finishLockedRecording(action: .send)?.value
            XCTAssertEqual(delivered, "I like coffee.")
            XCTAssertEqual(service.calls.first?.1, .voice)
            XCTAssertFalse(model.isLocked)
        }

        // 2. 锁定态点击显式「转文字」进入确认页
        do {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            await model.beginPress()?.value
            model.move(x: 100, y: -70, width: 200, dx: 0, dy: -70)
            recorder.tick(1.5, 0.5)
            await model.finishLockedRecording(action: .transcribe)?.value
            XCTAssertEqual(model.phase, .confirming)
            XCTAssertEqual(model.confirmationText, "I like coffee.")
            model.cancelTextConfirmation()
        }

        // 3. 锁定态不足 1 秒点击发送应被 1s 防线拦截丢弃
        do {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            await model.beginPress()?.value
            model.move(x: 100, y: -70, width: 200, dx: 0, dy: -70)
            recorder.tick(0.6, 0.5)
            let url = try XCTUnwrap(recorder.lastURL)
            XCTAssertNil(model.finishLockedRecording(action: .send))
            XCTAssertEqual(model.phase, .idle)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertTrue(service.calls.isEmpty)
        }
    }

    func testAutoCancelAtLeftSwipeLimitAndInterruptionPreservesLockedRecording() async throws {
        // 1. 左滑达 -120pt 立即自动取消并删除临时文件
        do {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            await model.beginPress()?.value
            let url = try XCTUnwrap(recorder.lastURL)
            recorder.tick(1.5, 0.5)
            model.move(x: -20, y: 0, width: 200, dx: -120, dy: 0)
            XCTAssertEqual(model.phase, .idle)
            XCTAssertFalse(model.isHolding)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            XCTAssertTrue(service.calls.isEmpty)
        }

        // 2. 锁定态下遭遇退后台 / 系统中断必须完整封存文件切入失败重试态
        do {
            let recorder = try ChatVoiceTestRecorder()
            defer { recorder.cleanup() }
            let service = ChatVoiceTestService()
            let model = ChatVoiceInputModel(recorder: recorder, service: service)
            await model.beginPress()?.value
            let url = try XCTUnwrap(recorder.lastURL)
            model.move(x: 100, y: -70, width: 200, dx: 0, dy: -70)
            recorder.tick(2.0, 0.5)
            model.suspend()
            XCTAssertEqual(model.phase, .failed)
            XCTAssertFalse(model.isLocked)
            XCTAssertNotNil(model.file)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            XCTAssertTrue(service.calls.isEmpty)
            model.discard()
        }
    }
}

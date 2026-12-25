import Foundation
import XCTest
@testable import EnglishLearning

/// 所有模型、设备替身和服务替身都在 MainActor 上，和生产协议的隔离要求一致。
/// 测试只用几字节的真实文件验证保存/删除；不会访问麦克风，也不会解码这些字节。
@MainActor
final class LessonSpeakingModelTests: XCTestCase {
    func testSheetShowsOneStepAndAutomaticallySubmitsAfterManualStop() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        let model = fixture.model
        XCTAssertEqual(model.step, .listen)
        model.prepareRecording()
        XCTAssertEqual(model.step, .record)
        XCTAssertEqual(fixture.device.permissionCalls, 0, "进入第二步不应自动申请麦克风")
        XCTAssertTrue(fixture.service.uploads.isEmpty)
        await model.startRecording()
        fixture.device.onUpdate?(1.5, 0.5)
        let upload = SpeakingModelGate<LessonRecording>("自动上传已进入")
        let transcription = SpeakingModelGate<LessonRecording>("自动转写已进入")
        fixture.service.uploadHandler = { _ in try await upload.wait() }
        fixture.service.transcribeHandler = { _ in try await transcription.wait() }
        // 测试调用与大录音键相同的入口，不再手动调用 submit，证明停录会自动接上网络流程。
        let operation = Task { await model.finishRecording() }
        await fulfillment(of: [upload.entered], timeout: 2)
        XCTAssertEqual(model.phase, .uploading)
        XCTAssertEqual(model.step, .record)
        XCTAssertEqual(fixture.device.stopCalls, 1)
        XCTAssertNil(model.nextTarget(in: [fixture.first, fixture.second]))
        upload.resolve(.success(modelRecording()))
        await fulfillment(of: [transcription.entered], timeout: 2)
        XCTAssertEqual(model.phase, .transcribing)
        XCTAssertEqual(model.step, .record)
        transcription.resolve(.success(modelRecording(status: "COMPLETED", transcript: "Hello, word.")))
        await operation.value
        XCTAssertEqual(model.step, .compare)
        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(model.result?.transcript, "Hello, word.")
        XCTAssertEqual(fixture.service.uploads.count, 1)
    }

    func testNextSentenceStartsAtListenAndCompletedResultsSurviveSwitchAndClose() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        let model = fixture.model
        let targets = [fixture.first, fixture.second]
        model.selectNext(in: targets)
        XCTAssertEqual(model.target, fixture.first, "尚未完成对比不能越过当前步骤")
        await model.startRecording()
        fixture.device.onUpdate?(1.5, 0.5)
        await model.finishRecording()
        let firstFile = try XCTUnwrap(model.fileURL)
        model.togglePlayback()
        model.selectNext(in: targets)
        XCTAssertEqual(model.target, fixture.second)
        XCTAssertEqual(model.step, .listen)
        XCTAssertFalse(model.isPlaying)
        XCTAssertNil(model.fileURL, "新句子不能显示上一句的文件或结果")
        XCTAssertNil(model.result)
        XCTAssertEqual(model.history.first?.status, "COMPLETED")
        // 第二句用自己的服务返回值；否则模型应拒绝把第一句结果误放到第二句。
        fixture.service.uploadHandler = { _ in modelRecording(id: "100", index: 2) }
        fixture.service.transcribeHandler = { _ in
            modelRecording(id: "100", index: 2, status: "COMPLETED", transcript: "Another sentence.")
        }
        await model.startRecording()
        fixture.device.onUpdate?(1, 0.5)
        await model.finishRecording()
        XCTAssertEqual(model.step, .compare)
        XCTAssertNil(model.nextTarget(in: targets), "最后一句必须结束，不回绕到第一句")
        model.selectNext(in: targets)
        XCTAssertEqual(model.target, fixture.second)
        model.close()
        model.select(fixture.first)
        XCTAssertEqual(model.step, .compare)
        XCTAssertEqual(model.fileURL, firstFile)
        XCTAssertEqual(model.result?.transcript, "Hello, world.")
        XCTAssertEqual(Set(model.history.map(\.id)), ["99", "100"])
    }

    func testClosingDuringRecordingKeepsDraftAtRecordStepWithoutAutomaticUpload() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.model.startRecording()
        fixture.device.onUpdate?(1, 0.5)
        let file = try XCTUnwrap(fixture.model.fileURL)
        // sheet 的下滑绑定和关闭按钮都调用 close；它必须先停设备，再清掉可见目标。
        fixture.model.close()
        XCTAssertNil(fixture.model.target)
        XCTAssertEqual(fixture.device.stopCalls, 1)
        XCTAssertTrue(fixture.service.uploads.isEmpty)
        fixture.model.select(fixture.first)
        XCTAssertEqual(fixture.model.step, .record)
        XCTAssertEqual(fixture.model.fileURL, file)
        XCTAssertTrue(fixture.model.canSubmit)
        await fixture.model.submit()
        XCTAssertEqual(fixture.model.step, .compare)
    }

    func testAutomaticUploadFailureRemainsAtRecordStepAndRetryReusesDraft() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.model.startRecording()
        fixture.device.onUpdate?(1, 0.5)
        fixture.service.uploadHandler = { _ in throw SpeakingModelError.simulated }
        await fixture.model.finishRecording()
        XCTAssertEqual(fixture.model.step, .record)
        XCTAssertEqual(fixture.model.phase, .failed)
        let firstKey = try XCTUnwrap(fixture.service.uploads.first?.idempotencyKey)
        fixture.model.close()
        fixture.model.select(fixture.first)
        fixture.service.uploadHandler = nil
        await fixture.model.submit()
        XCTAssertEqual(fixture.model.step, .compare)
        XCTAssertEqual(fixture.service.uploads.map(\.idempotencyKey), [firstKey, firstKey])
        // 重新练习只切回录音页，旧结果与文件会一直保留到新录音真正启动成功。
        fixture.model.prepareRecording()
        XCTAssertEqual(fixture.model.step, .record)
        XCTAssertNotNil(fixture.model.result)
        XCTAssertNotNil(fixture.model.fileURL)
    }

    func testCancelledRetakeCanReturnToComparisonAndReopeningRestoresCompletedStep() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        await fixture.model.submit()
        let originalFile = try XCTUnwrap(fixture.model.fileURL)
        fixture.model.prepareRecording()
        XCTAssertEqual(fixture.model.step, .record)
        XCTAssertTrue(fixture.model.canReviewResult)
        fixture.model.reviewResult()
        XCTAssertEqual(fixture.model.step, .compare)
        XCTAssertEqual(fixture.model.nextTarget(in: [fixture.first, fixture.second]), fixture.second)
        fixture.model.prepareRecording()
        fixture.model.close()
        fixture.model.select(fixture.first)
        XCTAssertEqual(fixture.model.step, .compare, "未启动重录就关闭，应直接恢复完成结果")
        XCTAssertEqual(fixture.model.fileURL, originalFile)
        fixture.model.togglePlayback()
        XCTAssertEqual(fixture.device.playedURLs, [originalFile])
        // 权限失败也没有替换旧文件；仍允许返回已有对比，不必重录才能继续下一句。
        fixture.device.permission = false
        await fixture.model.startRecording()
        XCTAssertEqual(fixture.model.step, .record)
        XCTAssertTrue(fixture.model.canReviewResult)
        fixture.model.reviewResult()
        XCTAssertEqual(fixture.model.phase, .done)
        XCTAssertEqual(fixture.model.step, .compare)
        XCTAssertEqual(fixture.model.fileURL, originalFile)
        XCTAssertEqual(fixture.service.uploads.count, 1)
    }

    func testDurationLimitAutomaticallySubmitsButImmediateCloseCancelsThatIntent() async throws {
        for closesImmediately in [false, true] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            fixture.service.capabilityValue = modelCapabilities(duration: 1_000)
            await fixture.ready()
            await fixture.model.startRecording()
            let transcribed = expectation(description: "达到上限后自动转写")
            transcribed.isInverted = closesImmediately
            fixture.service.transcribeHandler = { _ in
                transcribed.fulfill()
                return modelRecording(status: "COMPLETED", transcript: "Hello.")
            }
            fixture.device.onUpdate?(1, 0.5)
            if closesImmediately { fixture.model.close() }
            await fulfillment(of: [transcribed], timeout: closesImmediately ? 0.1 : 2)
            if closesImmediately {
                fixture.model.select(fixture.first)
                XCTAssertEqual(fixture.model.step, .record)
                XCTAssertTrue(fixture.model.canSubmit)
                XCTAssertTrue(fixture.service.uploads.isEmpty)
            } else {
                XCTAssertEqual(fixture.model.step, .compare)
                XCTAssertEqual(fixture.service.uploads.count, 1)
            }
            XCTAssertEqual(fixture.device.stopCalls, 1)
        }
    }

    func testStoreReusesSameLessonButIsolatesLessonsAndStoreInstances() {
        // === 比较对象身份，区别于两个对象的字段值恰好相同。
        // Store 按登录服务实例隔离；这里只取模型，不申请权限或调用真实录音设备。
        let service = SpeakingModelService()
        let store = LessonSpeakingStore()
        let sameAccountFirst = store.model(lessonId: "10", service: service)
        let sameAccountAgain = store.model(lessonId: "10", service: service)
        let otherLesson = store.model(lessonId: "11", service: service)
        let otherStore = LessonSpeakingStore()
        let otherAccount = otherStore.model(lessonId: "10", service: SpeakingModelService())
        XCTAssertTrue(sameAccountFirst === sameAccountAgain)
        XCTAssertFalse(sameAccountFirst === otherLesson)
        XCTAssertFalse(sameAccountFirst === otherAccount)
        XCTAssertEqual(otherLesson.lessonId, "11")
        XCTAssertEqual(otherAccount.lessonId, "10")
        XCTAssertTrue(service.events.isEmpty, "取缓存不应主动发起任何网络请求")
    }

    func testFullLifecycleExposesEveryPhaseAndUploadsRealFile() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        let model = fixture.model
        XCTAssertEqual(model.phase, .idle)
        XCTAssertFalse(model.canRecord)
        XCTAssertFalse(model.canSubmit)
        await fixture.ready()
        XCTAssertTrue(model.canRecord)

        await model.startRecording()
        XCTAssertEqual(model.phase, .recording)
        XCTAssertTrue(model.isBusy)
        XCTAssertFalse(model.canRecord)
        XCTAssertFalse(model.canSubmit)
        fixture.device.onUpdate?(1.5, 0.4)
        model.stopRecording()
        XCTAssertEqual(model.phase, .idle)
        XCTAssertEqual(model.durationMs, 1_500)
        XCTAssertTrue(model.canSubmit)
        let fileURL = try XCTUnwrap(model.fileURL)

        // 每道闸门在服务已被调用后暂停，先观察中间状态，再由测试明确放行。
        let upload = SpeakingModelGate<LessonRecording>("上传已进入")
        let transcription = SpeakingModelGate<LessonRecording>("转写已进入")
        fixture.service.uploadHandler = { _ in try await upload.wait() }
        fixture.service.transcribeHandler = { _ in try await transcription.wait() }
        let operation = Task { @MainActor in await model.submit() }
        await fulfillment(of: [upload.entered], timeout: 2)
        XCTAssertEqual(model.phase, .uploading)
        XCTAssertTrue(model.isBusy)
        XCTAssertFalse(model.canSubmit)
        XCTAssertEqual(fixture.service.uploads.count, 1)
        // 闸门仍挂起时用不抛错的断言；即使参数不符，也会走到下方 resolve 释放任务。
        let call = fixture.service.uploads.first
        XCTAssertNotNil(call)
        XCTAssertEqual(call?.lessonId, "10")
        XCTAssertEqual(call?.target, fixture.first)
        XCTAssertEqual(call?.fileURL, fileURL)
        XCTAssertEqual(call?.durationMs, 1_500)
        XCTAssertEqual(call?.bytes, SpeakingModelDevice.audioBytes)

        upload.resolve(.success(modelRecording()))
        await fulfillment(of: [transcription.entered], timeout: 2)
        XCTAssertEqual(model.phase, .transcribing)
        XCTAssertTrue(model.isBusy)
        XCTAssertEqual(model.history.map(\.id), ["99"])
        transcription.resolve(.success(modelRecording(status: "COMPLETED", transcript: "Hello, world.")))
        await operation.value
        XCTAssertEqual(model.phase, .done)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(model.result?.transcript, "Hello, world.")
        XCTAssertEqual(model.history.map(\.status), ["COMPLETED"])
        XCTAssertEqual(model.fileURL, fileURL)
        XCTAssertEqual(try Data(contentsOf: fileURL), SpeakingModelDevice.audioBytes)
        XCTAssertEqual(fixture.service.events, ["capabilities", "upload", "transcribe"])
    }

    func testLeavingSpeakingTabStopsRecordingAndRetainsDraft() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        var actions = LessonSentenceActionState()
        actions.toggleSentence(fixture.first.sentenceIndex, closeContent: { fixture.model.close() })
        actions.select(.speaking, closeContent: { fixture.model.close() })
        await fixture.ready()
        await fixture.model.startRecording()
        fixture.device.onUpdate?(1.5, 0.4)
        XCTAssertEqual(fixture.model.phase, .recording)

        // 使用 Tab 的真实切换入口调用既有 close：先停止设备，再从可见内容中移除目标。
        actions.select(.dictation, closeContent: { fixture.model.close() })
        XCTAssertNil(fixture.model.target)
        XCTAssertEqual(actions.selectedTab, .dictation)
        actions.select(.speaking, closeContent: { fixture.model.close() })
        fixture.model.select(fixture.first)
        XCTAssertNotEqual(fixture.model.phase, .recording)
        XCTAssertEqual(fixture.model.durationMs, 1_500)
        let file = try XCTUnwrap(fixture.model.fileURL)
        XCTAssertEqual(try Data(contentsOf: file), SpeakingModelDevice.audioBytes,
                       "离开 Tab 不能丢掉尚未上传的跟读草稿")
        XCTAssertTrue(fixture.model.canSubmit)
    }

    func testDeniedPermissionFailsWithoutStartingDevice() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        fixture.device.permission = false
        await fixture.model.startRecording()
        XCTAssertEqual(fixture.model.phase, .failed)
        XCTAssertTrue(fixture.model.permissionDenied)
        XCTAssertFalse(fixture.model.isRequestingPermission)
        XCTAssertEqual(fixture.device.startCalls, 0)
        XCTAssertNil(fixture.model.fileURL)
        XCTAssertFalse(fixture.model.canSubmit)
        XCTAssertTrue(fixture.model.message?.contains("麦克风权限") == true)
    }

    func testDelayedPermissionAfterSuspendSelectionOrCloseNeverStartsRecording() async throws {
        for action in ["suspend", "select", "close"] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            let permission = SpeakingModelGate<Bool>("权限请求已进入")
            fixture.device.permissionHandler = { (try? await permission.wait()) ?? false }
            let operation = Task { @MainActor in await fixture.model.startRecording() }
            await fulfillment(of: [permission.entered], timeout: 2)
            XCTAssertTrue(fixture.model.isRequestingPermission)
            XCTAssertFalse(fixture.model.canRecord)
            if action == "suspend" { fixture.model.suspend() }
            if action == "select" { fixture.model.select(fixture.second) }
            if action == "close" { fixture.model.close() }
            permission.resolve(.success(true))
            await operation.value
            XCTAssertEqual(fixture.device.startCalls, 0, action)
            XCTAssertFalse(fixture.model.isRequestingPermission, action)
            XCTAssertEqual(fixture.model.phase, .idle, action)
            XCTAssertNil(fixture.model.fileURL, action)
            XCTAssertEqual(fixture.model.target, action == "close" ? nil : (action == "select" ? fixture.second : fixture.first))
        }
    }

    func testOldPermissionCannotClearNewPermissionRequestOrStartDevice() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        let oldPermission = SpeakingModelGate<Bool>("旧权限请求")
        let newPermission = SpeakingModelGate<Bool>("新权限请求")
        fixture.device.permissionHandler = { (try? await oldPermission.wait()) ?? false }
        let oldTask = Task { @MainActor in await fixture.model.startRecording() }
        await fulfillment(of: [oldPermission.entered], timeout: 2)
        fixture.model.select(fixture.second)
        fixture.device.permissionHandler = { (try? await newPermission.wait()) ?? false }
        let newTask = Task { @MainActor in await fixture.model.startRecording() }
        await fulfillment(of: [newPermission.entered], timeout: 2)
        oldPermission.resolve(.success(true))
        await oldTask.value
        XCTAssertTrue(fixture.model.isRequestingPermission, "旧请求的 defer 不能清掉新请求的忙碌标志")
        XCTAssertEqual(fixture.device.startCalls, 0)
        newPermission.resolve(.success(true))
        await newTask.value
        XCTAssertEqual(fixture.device.startCalls, 1)
        XCTAssertEqual(fixture.model.phase, .recording)
        XCTAssertEqual(fixture.model.target, fixture.second)
    }

    func testRepeatedStartAndSubmitAreBlockedWhilePermissionIsPendingOrRecording() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        let permission = SpeakingModelGate<Bool>("重录权限请求")
        fixture.device.permissionHandler = { (try? await permission.wait()) ?? false }
        let operation = Task { @MainActor in await fixture.model.startRecording() }
        await fulfillment(of: [permission.entered], timeout: 2)
        await fixture.model.startRecording()
        await fixture.model.submit()
        XCTAssertEqual(fixture.device.permissionCalls, 2, "第一次录音和本次重录各请求一次权限")
        XCTAssertEqual(fixture.device.startCalls, 1)
        XCTAssertTrue(fixture.service.uploads.isEmpty)
        permission.resolve(.success(true))
        await operation.value
        await fixture.model.startRecording()
        await fixture.model.submit()
        XCTAssertEqual(fixture.device.startCalls, 2)
        XCTAssertEqual(fixture.device.permissionCalls, 2)
        XCTAssertTrue(fixture.service.uploads.isEmpty)
        XCTAssertEqual(fixture.model.phase, .recording)
    }

    func testUploadFailurePreservesBytesAndRetryUsesSameIdempotencyKey() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        let fileURL = try XCTUnwrap(fixture.model.fileURL)
        fixture.service.uploadHandler = { _ in throw SpeakingModelError.simulated }
        await fixture.model.submit()
        XCTAssertEqual(fixture.model.phase, .failed)
        XCTAssertTrue(fixture.model.canSubmit)
        XCTAssertNil(fixture.model.result)
        XCTAssertTrue(fixture.service.transcriptions.isEmpty)
        XCTAssertEqual(try Data(contentsOf: fileURL), SpeakingModelDevice.audioBytes)
        let firstCall = try XCTUnwrap(fixture.service.uploads.first)

        fixture.service.uploadHandler = nil
        await fixture.model.submit()
        XCTAssertEqual(fixture.model.phase, .done)
        XCTAssertEqual(fixture.service.uploads.count, 2)
        XCTAssertEqual(fixture.service.uploads.map(\.idempotencyKey), [firstCall.idempotencyKey, firstCall.idempotencyKey])
        XCTAssertEqual(fixture.service.uploads.map(\.fileURL), [fileURL, fileURL])
        XCTAssertEqual(fixture.service.uploads.map(\.bytes), [SpeakingModelDevice.audioBytes, SpeakingModelDevice.audioBytes])
        XCTAssertEqual(fixture.service.transcriptions, ["99"])
    }

    func testTranscriptionErrorAndFailedStatusRetryWithoutUploadingAgain() async throws {
        // HTTP/传输抛错和服务成功返回 FAILED 是两条不同分支，都应保留已上传的 recording.id。
        for throwsError in [true, false] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.recordDraft()
            fixture.service.transcribeHandler = { _ in
                if throwsError { throw SpeakingModelError.simulated }
                return modelRecording(status: "FAILED")
            }
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .failed)
            XCTAssertEqual(fixture.model.result?.id, "99")
            XCTAssertTrue(fixture.model.canSubmit)
            XCTAssertEqual(fixture.model.history.map(\.id), ["99"])
            fixture.service.transcribeHandler = nil
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .done)
            XCTAssertEqual(fixture.service.uploads.count, 1)
            XCTAssertEqual(fixture.service.transcriptions, ["99", "99"])
            XCTAssertEqual(fixture.model.history.map(\.id), ["99"], "重试更新同一条历史，不能插入重复项")
            XCTAssertEqual(fixture.model.history.first?.status, "COMPLETED")
        }
    }

    func testProcessingPollsOnlyGETUntilCompleted() async throws {
        let pause = SpeakingModelGate<Void>("第一次轮询等待")
        var waits = 0
        let fixture = try SpeakingModelFixture(pollLimit: 5, wait: {
            waits += 1
            if waits == 1 { try await pause.wait() }
        })
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        fixture.service.transcribeHandler = { _ in modelRecording(status: "PROCESSING") }
        var gets = 0
        fixture.service.historyHandler = { _ in
            gets += 1
            // 第一次列表暂时没有目标 ID，也必须继续等，不能把另一条记录当成结果。
            if gets == 1 { return [modelRecording(id: "100", status: "COMPLETED", transcript: "Other.")] }
            if gets == 2 { return [modelRecording(status: "PROCESSING")] }
            return [modelRecording(status: "COMPLETED", transcript: "Hello.")]
        }
        let operation = Task { @MainActor in await fixture.model.submit() }
        await fulfillment(of: [pause.entered], timeout: 2)
        XCTAssertEqual(fixture.model.phase, .transcribing)
        XCTAssertEqual(fixture.model.result?.status, "PROCESSING")
        XCTAssertTrue(fixture.service.historyLessons.isEmpty, "等待结束之前不能抢先 GET")
        // Void() 表示没有返回数据的成功，只用于放行被暂停的轮询等待。
        pause.resolve(.success(Void()))
        await operation.value
        XCTAssertEqual(fixture.model.phase, .done)
        XCTAssertEqual(fixture.model.result?.transcript, "Hello.")
        XCTAssertEqual(waits, 3)
        XCTAssertEqual(fixture.service.historyLessons, ["10", "10", "10"])
        XCTAssertEqual(fixture.service.transcriptions, ["99"], "轮询不能重复 POST 转写")
        XCTAssertEqual(fixture.service.uploads.count, 1)
        XCTAssertEqual(fixture.service.events, ["capabilities", "upload", "transcribe", "recordings", "recordings", "recordings"])
    }

    func testProcessingBudgetExhaustionKeepsRecordingAndAllowsTranscriptionRetry() async throws {
        for limit in [0, 2] {
            var waits = 0
            let fixture = try SpeakingModelFixture(pollLimit: limit, wait: { waits += 1 })
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.recordDraft()
            fixture.service.transcribeHandler = { _ in modelRecording(status: "PROCESSING") }
            fixture.service.historyHandler = { _ in [modelRecording(status: "PROCESSING")] }
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .failed)
            XCTAssertEqual(fixture.model.result?.status, "PROCESSING")
            XCTAssertTrue(fixture.model.message?.contains("仍在处理中") == true)
            XCTAssertEqual(waits, limit)
            XCTAssertEqual(fixture.service.historyLessons.count, limit)
            XCTAssertEqual(fixture.service.transcriptions, ["99"])
            XCTAssertTrue(fixture.model.canSubmit)
            let url = try XCTUnwrap(fixture.model.fileURL)
            XCTAssertEqual(try Data(contentsOf: url), SpeakingModelDevice.audioBytes)
            fixture.service.transcribeHandler = nil
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .done)
            XCTAssertEqual(fixture.service.uploads.count, 1)
            XCTAssertEqual(fixture.service.transcriptions, ["99", "99"])
            XCTAssertEqual(fixture.service.historyLessons.count, limit)
        }
    }

    func testUnavailableClosesBothEntrypointsUntilCapabilityRefresh() async throws {
        for fromPoll in [false, true] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.recordDraft()
            fixture.service.transcribeHandler = { _ in modelRecording(status: fromPoll ? "PROCESSING" : "UNAVAILABLE") }
            fixture.service.historyHandler = { _ in [modelRecording(status: "UNAVAILABLE")] }
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .failed)
            XCTAssertEqual(fixture.model.result?.status, "UNAVAILABLE")
            XCTAssertNil(fixture.model.capabilities)
            XCTAssertNotNil(fixture.model.capabilityMessage)
            XCTAssertFalse(fixture.model.canRecord)
            XCTAssertFalse(fixture.model.canSubmit)
            await fixture.model.startRecording()
            await fixture.model.submit()
            XCTAssertEqual(fixture.device.startCalls, 1)
            XCTAssertEqual(fixture.service.uploads.count, 1)
            XCTAssertEqual(fixture.service.transcriptions, ["99"])
            XCTAssertEqual(fixture.service.historyLessons.count, fromPoll ? 1 : 0)
            await fixture.model.refreshCapability()
            XCTAssertTrue(fixture.model.canRecord)
            XCTAssertTrue(fixture.model.canSubmit)
        }
    }

    func testDuplicateSubmitAndStartCannotOverlapUploadOrTranscription() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        let upload = SpeakingModelGate<LessonRecording>("上传暂停")
        let transcription = SpeakingModelGate<LessonRecording>("转写暂停")
        fixture.service.uploadHandler = { _ in try await upload.wait() }
        fixture.service.transcribeHandler = { _ in try await transcription.wait() }
        let operation = Task { @MainActor in await fixture.model.submit() }
        await fulfillment(of: [upload.entered], timeout: 2)
        await fixture.model.submit()
        await fixture.model.startRecording()
        fixture.model.togglePlayback()
        XCTAssertEqual(fixture.service.uploads.count, 1)
        XCTAssertTrue(fixture.service.transcriptions.isEmpty)
        XCTAssertEqual(fixture.device.permissionCalls, 1)
        XCTAssertTrue(fixture.device.playedURLs.isEmpty)
        upload.resolve(.success(modelRecording()))
        await fulfillment(of: [transcription.entered], timeout: 2)
        await fixture.model.submit()
        await fixture.model.startRecording()
        fixture.model.togglePlayback()
        XCTAssertEqual(fixture.service.uploads.count, 1)
        XCTAssertEqual(fixture.service.transcriptions, ["99"])
        XCTAssertEqual(fixture.device.startCalls, 1)
        XCTAssertEqual(fixture.device.permissionCalls, 1)
        XCTAssertTrue(fixture.device.playedURLs.isEmpty)
        transcription.resolve(.success(modelRecording(status: "COMPLETED", transcript: "Hello.")))
        await operation.value
        XCTAssertEqual(fixture.model.phase, .done)
    }

    func testLateUploadAfterSelectionOrCloseCannotPolluteEitherDraftOrHistory() async throws {
        for closesPage in [false, true] {
            for fails in [false, true] {
                let fixture = try SpeakingModelFixture()
                defer { fixture.cleanup() }
                await fixture.ready()
                await fixture.recordDraft()
                let oldURL = try XCTUnwrap(fixture.model.fileURL)
                let upload = SpeakingModelGate<LessonRecording>("旧上传暂停")
                fixture.service.uploadHandler = { _ in try await upload.wait() }
                let operation = Task { @MainActor in await fixture.model.submit() }
                await fulfillment(of: [upload.entered], timeout: 2)
                if closesPage { fixture.model.close() } else { fixture.model.select(fixture.second) }
                XCTAssertEqual(fixture.model.phase, .idle)
                XCTAssertNil(fixture.model.fileURL)
                upload.resolve(fails ? .failure(SpeakingModelError.simulated) : .success(modelRecording()))
                await operation.value
                XCTAssertEqual(fixture.model.target, closesPage ? nil : fixture.second)
                XCTAssertEqual(fixture.model.phase, .idle)
                XCTAssertNil(fixture.model.result)
                XCTAssertTrue(fixture.model.history.isEmpty)
                XCTAssertTrue(fixture.service.transcriptions.isEmpty)
                fixture.model.select(fixture.first)
                XCTAssertEqual(fixture.model.phase, .failed)
                XCTAssertEqual(fixture.model.fileURL, oldURL)
                XCTAssertNil(fixture.model.result)
                XCTAssertEqual(fixture.model.message, "操作已暂停，录音已保留，可重试继续。")
                XCTAssertEqual(try Data(contentsOf: oldURL), SpeakingModelDevice.audioBytes)
            }
        }
    }

    func testLateTranscriptionOrPollAfterSelectionOrCloseDoesNotPublishResult() async throws {
        for stage in ["transcribe", "poll"] {
            for closesPage in [false, true] {
                let fixture = try SpeakingModelFixture()
                defer { fixture.cleanup() }
                await fixture.ready()
                await fixture.recordDraft()
                let transcription = SpeakingModelGate<LessonRecording>("旧转写暂停")
                let poll = SpeakingModelGate<[LessonRecording]>("旧 GET 暂停")
                fixture.service.transcribeHandler = { _ in
                    if stage == "transcribe" { return try await transcription.wait() }
                    return modelRecording(status: "PROCESSING")
                }
                fixture.service.historyHandler = { _ in try await poll.wait() }
                let operation = Task { @MainActor in await fixture.model.submit() }
                await fulfillment(of: [stage == "transcribe" ? transcription.entered : poll.entered], timeout: 2)
                let retainedStatus = fixture.model.result?.status
                if closesPage { fixture.model.close() } else { fixture.model.select(fixture.second) }
                let completed = modelRecording(status: "COMPLETED", transcript: "不能显示的迟到结果")
                if stage == "transcribe" { transcription.resolve(.success(completed)) }
                else { poll.resolve(.success([completed])) }
                await operation.value
                XCTAssertEqual(fixture.model.phase, .idle)
                XCTAssertNil(fixture.model.result)
                XCTAssertEqual(fixture.model.target, closesPage ? nil : fixture.second)
                XCTAssertEqual(fixture.model.history.first?.status, retainedStatus)
                XCTAssertNil(fixture.model.history.first?.transcript)
                fixture.model.select(fixture.first)
                XCTAssertEqual(fixture.model.phase, .failed)
                XCTAssertEqual(fixture.model.result?.status, retainedStatus)
                XCTAssertEqual(fixture.model.message, "操作已暂停，录音已保留，可重试继续。")
            }
        }
    }

    func testSuspendDuringPollWaitPreventsNextGET() async throws {
        let pause = SpeakingModelGate<Void>("轮询间隔暂停")
        let fixture = try SpeakingModelFixture(wait: { try await pause.wait() })
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        fixture.service.transcribeHandler = { _ in modelRecording(status: "PROCESSING") }
        let operation = Task { @MainActor in await fixture.model.submit() }
        await fulfillment(of: [pause.entered], timeout: 2)
        fixture.model.suspend()
        // Void() 表示没有返回数据的成功，只用于放行被暂停的轮询等待。
        pause.resolve(.success(Void()))
        await operation.value
        XCTAssertEqual(fixture.model.phase, .failed)
        XCTAssertTrue(fixture.service.historyLessons.isEmpty)
        XCTAssertEqual(fixture.model.result?.status, "PROCESSING")
        XCTAssertEqual(fixture.model.message, "操作已暂停，录音已保留，可重试继续。")
    }

    func testLateOldUploadCannotOverwriteNewRecordingForSameTarget() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        let upload = SpeakingModelGate<LessonRecording>("旧录音上传")
        fixture.service.uploadHandler = { _ in try await upload.wait() }
        let oldTask = Task { @MainActor in await fixture.model.submit() }
        await fulfillment(of: [upload.entered], timeout: 2)
        // 先验证键存在，但不提前抛错，以便下方一定能释放仍在等待的旧上传。
        let oldKey = fixture.service.uploads.first?.idempotencyKey
        XCTAssertNotNil(oldKey)
        fixture.model.suspend()
        await fixture.recordDraft()
        let newURL = fixture.model.fileURL
        fixture.service.uploadHandler = { _ in modelRecording(id: "100") }
        fixture.service.transcribeHandler = { _ in modelRecording(id: "100", status: "COMPLETED", transcript: "New.") }
        await fixture.model.submit()
        XCTAssertEqual(fixture.model.phase, .done)
        upload.resolve(.success(modelRecording()))
        await oldTask.value
        XCTAssertEqual(fixture.model.phase, .done)
        XCTAssertEqual(fixture.model.fileURL, newURL)
        XCTAssertEqual(fixture.model.result?.id, "100")
        XCTAssertEqual(fixture.model.result?.transcript, "New.")
        XCTAssertEqual(fixture.model.history.map(\.id), ["100"])
        XCTAssertEqual(fixture.service.transcriptions, ["100"])
        XCTAssertNotEqual(fixture.service.uploads.last?.idempotencyKey, oldKey, "重录必须换幂等键")
    }

    func testNewRecordingReplacesOldFileOnlyAfterSuccessfulStart() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        let oldURL = try XCTUnwrap(fixture.model.fileURL)
        fixture.device.permission = false
        await fixture.model.startRecording()
        XCTAssertEqual(fixture.model.phase, .failed)
        XCTAssertEqual(fixture.model.fileURL, oldURL)
        XCTAssertEqual(fixture.model.durationMs, 1_500)
        XCTAssertEqual(try Data(contentsOf: oldURL), SpeakingModelDevice.audioBytes)

        fixture.device.permission = true
        fixture.device.startError = SpeakingModelError.simulated
        await fixture.model.startRecording()
        XCTAssertEqual(fixture.model.phase, .failed)
        XCTAssertFalse(fixture.model.permissionDenied)
        XCTAssertEqual(fixture.model.fileURL, oldURL)
        XCTAssertEqual(try Data(contentsOf: oldURL), SpeakingModelDevice.audioBytes)
        fixture.device.startError = nil
        await fixture.model.startRecording()
        let newURL = try XCTUnwrap(fixture.model.fileURL)
        XCTAssertEqual(fixture.model.phase, .recording)
        XCTAssertNotEqual(newURL, oldURL)
        XCTAssertEqual(fixture.model.durationMs, 0)
        XCTAssertNil(fixture.model.result)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
        XCTAssertEqual(try Data(contentsOf: newURL), SpeakingModelDevice.audioBytes)
    }

    func testPlaybackTogglesFinishesNaturallyAndStopsOnSuspend() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        var audioUses = 0
        fixture.model.onWillUseAudio = { audioUses += 1 }
        await fixture.recordDraft()
        let url = try XCTUnwrap(fixture.model.fileURL)
        fixture.model.togglePlayback()
        XCTAssertTrue(fixture.model.isPlaying)
        XCTAssertEqual(fixture.device.playedURLs, [url])
        XCTAssertEqual(audioUses, 2, "录音与回放开始前都要让页面让出其他音频")
        fixture.device.onPlaybackFinished?()
        XCTAssertFalse(fixture.model.isPlaying)
        XCTAssertEqual(fixture.model.phase, .idle)
        fixture.model.togglePlayback()
        let stopsBeforeToggle = fixture.device.stopPlaybackCalls
        fixture.model.togglePlayback()
        XCTAssertFalse(fixture.model.isPlaying)
        XCTAssertEqual(fixture.device.stopPlaybackCalls, stopsBeforeToggle + 1)
        XCTAssertEqual(fixture.device.playedURLs.count, 2)
        fixture.model.togglePlayback()
        fixture.model.suspend()
        XCTAssertFalse(fixture.model.isPlaying)
        XCTAssertEqual(fixture.model.fileURL, url)
        XCTAssertEqual(fixture.model.phase, .idle)
    }

    func testPlaybackErrorDoesNotDiscardCompletedTranscription() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        await fixture.model.submit()
        fixture.device.playError = SpeakingModelError.simulated
        fixture.model.togglePlayback()
        XCTAssertFalse(fixture.model.isPlaying)
        XCTAssertEqual(fixture.model.phase, .done)
        XCTAssertEqual(fixture.model.result?.transcript, "Hello, world.")
        XCTAssertTrue(fixture.model.message?.contains("无法回放") == true)
        XCTAssertEqual(fixture.model.history.map(\.status), ["COMPLETED"])
    }

    func testDurationLimitUsesServerLimitWithOneMillisecondAnd120SecondBounds() async throws {
        // 每组都在边界前后各发送一次设备回调，不需要等真实时间过去。
        for item in [(server: 2_000, limit: 2_000), (server: 300_000, limit: 120_000), (server: 0, limit: 1)] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            fixture.service.capabilityValue = modelCapabilities(duration: item.server)
            await fixture.ready()
            XCTAssertEqual(fixture.model.maximumDurationMs, item.limit)
            await fixture.model.startRecording()
            fixture.device.onUpdate?(Double(item.limit - 1) / 1_000, 0.5)
            XCTAssertEqual(fixture.model.phase, .recording)
            XCTAssertEqual(fixture.device.stopCalls, 0)
            fixture.device.onUpdate?(Double(item.limit) / 1_000 + 0.25, 0.5)
            XCTAssertEqual(fixture.model.phase, .idle)
            XCTAssertEqual(fixture.model.durationMs, item.limit)
            XCTAssertEqual(fixture.device.stopCalls, 1)
            fixture.device.onUpdate?(500, 1)
            XCTAssertEqual(fixture.model.durationMs, item.limit, "停录后的迟到采样不能改写时长")
            XCTAssertEqual(fixture.device.stopCalls, 1)
        }
    }

    func testMeterRejectsNonFiniteTimeAndClampsLevels() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.model.startRecording()
        fixture.device.onUpdate?(1, 2)
        XCTAssertEqual(fixture.model.durationMs, 1_000)
        XCTAssertEqual(fixture.model.levels.count, 24)
        XCTAssertEqual(fixture.model.levels.last, 1)
        fixture.device.onUpdate?(.infinity, 0)
        fixture.device.onUpdate?(.nan, 0)
        XCTAssertEqual(fixture.model.durationMs, 1_000)
        XCTAssertEqual(fixture.model.levels.last, 1)
        fixture.device.onUpdate?(-1, -2)
        XCTAssertEqual(fixture.model.durationMs, 0)
        XCTAssertEqual(fixture.model.levels.last, 0)
        fixture.device.onUpdate?(1.5, .nan)
        XCTAssertEqual(fixture.model.levels.last, 0)
        XCTAssertEqual(fixture.model.durationMs, 1_500)
    }

    func testSmoothedLevelsApplyEMAFilterAndResetOnSentenceSwitch() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.model.startRecording()

        fixture.device.onUpdate?(0.5, 1.0)
        XCTAssertEqual(fixture.model.smoothedLevels.count, 24)
        XCTAssertEqual(fixture.model.smoothedLevels.last ?? 0, 0.65, accuracy: 0.001)

        fixture.device.onUpdate?(1.0, 0.0)
        XCTAssertEqual(fixture.model.smoothedLevels.last ?? 0, 0.65 * 0.35, accuracy: 0.001)

        fixture.model.select(fixture.second)
        XCTAssertTrue(fixture.model.smoothedLevels.allSatisfy { $0 == 0 })
    }

    func testTooShortAndStopFailureKeepFileButReportFailure() async throws {
        for stopFails in [false, true] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.model.startRecording()
            let url = try XCTUnwrap(fixture.model.fileURL)
            if stopFails {
                fixture.device.onUpdate?(1, 0.5)
                fixture.device.stopError = SpeakingModelError.simulated
            }
            fixture.model.stopRecording()
            XCTAssertEqual(fixture.model.phase, .failed)
            XCTAssertEqual(fixture.model.fileURL, url)
            XCTAssertEqual(try Data(contentsOf: url), SpeakingModelDevice.audioBytes)
            XCTAssertTrue(fixture.model.message?.contains(stopFails ? "录音未能完成" : "录音太短") == true)
            // 即使磁盘文件有字节、时长也非零，只要设备 stop 校验失败就不能提交。
            // 再主动调用 submit，确保不仅按钮禁用，模型入口也真正拦住了网络操作。
            XCTAssertFalse(fixture.model.canSubmit)
            await fixture.model.submit()
            XCTAssertTrue(fixture.service.uploads.isEmpty)
            XCTAssertTrue(fixture.service.transcriptions.isEmpty)
            XCTAssertEqual(try Data(contentsOf: url), SpeakingModelDevice.audioBytes)
            XCTAssertEqual(fixture.device.stopCalls, 1)
        }
    }

    func testSuspendAndInterruptionStopActiveRecordingAndRetainFile() async throws {
        for interrupted in [false, true] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.model.startRecording()
            fixture.device.onUpdate?(1.5, 0.5)
            let url = try XCTUnwrap(fixture.model.fileURL)
            if interrupted { fixture.device.onFailure?("测试音频中断") }
            else { fixture.model.suspend() }
            XCTAssertEqual(fixture.device.stopCalls, 1)
            XCTAssertEqual(fixture.model.phase, interrupted ? .failed : .idle)
            XCTAssertEqual(fixture.model.durationMs, 1_500)
            XCTAssertEqual(fixture.model.fileURL, url)
            XCTAssertEqual(try Data(contentsOf: url), SpeakingModelDevice.audioBytes)
            XCTAssertFalse(fixture.model.isPlaying)
            if interrupted { XCTAssertEqual(fixture.model.message, "测试音频中断") }
        }
    }

    func testHistoryFiltersLessonVersionAndSentenceAndSurvivesFetchFailure() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        fixture.service.historyHandler = { _ in [
            modelRecording(id: "1"),
            modelRecording(id: "2", lessonId: "11"),
            modelRecording(id: "3", version: 4),
            modelRecording(id: "4", index: 2)
        ] }
        await fixture.model.refreshHistory()
        XCTAssertEqual(fixture.service.historyLessons, ["10"])
        XCTAssertEqual(fixture.model.history.map(\.id), ["1", "3", "4"])
        XCTAssertEqual(fixture.model.recordings(for: fixture.first).map(\.id), ["1"])
        XCTAssertEqual(fixture.model.recordings(for: fixture.second).map(\.id), ["4"])
        let otherVersion = SpeakingTarget(contentVersion: 4, sentenceIndex: 1, text: "不同版本")
        XCTAssertEqual(fixture.model.recordings(for: otherVersion).map(\.id), ["3"])
        let sameIdentity = SpeakingTarget(contentVersion: 3, sentenceIndex: 1, text: "文字不参与历史归属过滤")
        XCTAssertEqual(fixture.model.recordings(for: sameIdentity).map(\.id), ["1"])
        fixture.service.historyHandler = { _ in throw SpeakingModelError.simulated }
        await fixture.model.refreshHistory()
        XCTAssertEqual(fixture.model.history.map(\.id), ["1", "3", "4"])
        XCTAssertNotNil(fixture.model.historyMessage)
        XCTAssertFalse(fixture.model.isLoadingHistory)
    }

    func testHistoryFailureAndNewUploadFailureRetainPreviouslyCompletedRecording() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        await fixture.model.submit()
        await fixture.recordDraft()
        XCTAssertNil(fixture.model.result, "新草稿还没有上传结果，但旧历史仍要保留")
        fixture.service.uploadHandler = { _ in throw SpeakingModelError.simulated }
        await fixture.model.submit()
        fixture.service.historyHandler = { _ in throw SpeakingModelError.simulated }
        await fixture.model.refreshHistory()
        XCTAssertEqual(fixture.model.phase, .failed)
        XCTAssertEqual(fixture.model.history.map(\.id), ["99"])
        XCTAssertEqual(fixture.model.history.first?.status, "COMPLETED")
        XCTAssertEqual(fixture.model.history.first?.transcript, "Hello, world.")
    }

    func testHistoryRequestStartedBeforeUploadMergesFreshDraftAndRejectsDuplicateRefresh() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        let history = SpeakingModelGate<[LessonRecording]>("历史列表暂停")
        fixture.service.historyHandler = { _ in try await history.wait() }
        let operation = Task { @MainActor in await fixture.model.refreshHistory() }
        await fulfillment(of: [history.entered], timeout: 2)
        XCTAssertTrue(fixture.model.isLoadingHistory)
        await fixture.model.refreshHistory()
        XCTAssertEqual(fixture.service.historyLessons.count, 1)
        await fixture.model.submit()
        // 旧列表即使包含相同 ID 的旧状态，也不能覆盖本机刚得到的完成状态。
        history.resolve(.success([modelRecording(), modelRecording(id: "88")]))
        await operation.value
        XCTAssertFalse(fixture.model.isLoadingHistory)
        XCTAssertNil(fixture.model.historyMessage)
        XCTAssertEqual(fixture.model.history.map(\.id), ["99", "88"])
        XCTAssertEqual(fixture.model.history.first?.status, "COMPLETED")
        XCTAssertEqual(fixture.model.history.first?.transcript, "Hello, world.")
    }

    func testHistoryUsesNewServerStatusInsteadOfUnfinishedLocalDraft() async throws {
        let fixture = try SpeakingModelFixture(pollLimit: 0)
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        fixture.service.transcribeHandler = { _ in modelRecording(status: "PROCESSING") }
        await fixture.model.submit()
        XCTAssertEqual(fixture.model.phase, .failed)
        XCTAssertEqual(fixture.model.history.first?.status, "PROCESSING")
        // 预算耗尽后服务端可能继续完成任务。刷新历史应采用这个新状态，
        // 不能让本地保存的 PROCESSING 永远遮住服务器的 COMPLETED。
        fixture.service.historyHandler = { _ in [
            modelRecording(status: "COMPLETED", transcript: "服务器稍后完成。")
        ] }
        await fixture.model.refreshHistory()
        XCTAssertEqual(fixture.model.history.map(\.id), ["99"])
        XCTAssertEqual(fixture.model.history.first?.status, "COMPLETED")
        XCTAssertEqual(fixture.model.history.first?.transcript, "服务器稍后完成。")
        XCTAssertEqual(fixture.service.transcriptions, ["99"], "刷新历史只查询列表，不再触发转写")
        XCTAssertEqual(fixture.service.uploads.count, 1)
    }

    func testUnavailableFailedAndPendingCapabilitiesKeepEntrypointsClosed() async throws {
        let fixture = try SpeakingModelFixture()
        defer { fixture.cleanup() }
        await fixture.ready()
        await fixture.recordDraft()
        let capability = SpeakingModelGate<SpeakingCapabilities>("能力刷新暂停")
        fixture.service.capabilityHandler = { try await capability.wait() }
        let operation = Task { @MainActor in await fixture.model.refreshCapability() }
        await fulfillment(of: [capability.entered], timeout: 2)
        XCTAssertTrue(fixture.model.isChecking)
        XCTAssertNil(fixture.model.capabilities)
        XCTAssertFalse(fixture.model.canRecord)
        XCTAssertFalse(fixture.model.canSubmit)
        await fixture.model.refreshCapability()
        await fixture.model.startRecording()
        await fixture.model.submit()
        XCTAssertEqual(fixture.service.capabilityCalls, 2)
        XCTAssertEqual(fixture.device.startCalls, 1)
        XCTAssertTrue(fixture.service.uploads.isEmpty)
        capability.resolve(.success(modelCapabilities(available: false)))
        await operation.value
        XCTAssertFalse(fixture.model.isChecking)
        XCTAssertFalse(fixture.model.canRecord)
        XCTAssertFalse(fixture.model.canSubmit)
        XCTAssertNotNil(fixture.model.capabilityMessage)
        fixture.service.capabilityHandler = { throw SpeakingModelError.simulated }
        await fixture.model.refreshCapability()
        XCTAssertNil(fixture.model.capabilities)
        XCTAssertFalse(fixture.model.isChecking)
        XCTAssertFalse(fixture.model.canRecord)
        XCTAssertFalse(fixture.model.canSubmit)
        XCTAssertEqual(fixture.model.phase, .idle, "能力检查失败不能破坏已有草稿")
    }

    func testInvalidUploadFileSizeIsRejectedWithoutCallingService() async throws {
        for size in [0, 5] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            fixture.service.capabilityValue = modelCapabilities(bytes: 4)
            await fixture.ready()
            await fixture.recordDraft()
            let url = try XCTUnwrap(fixture.model.fileURL)
            let bytes = Data(repeating: 0xA5, count: size)
            try bytes.write(to: url)
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .failed)
            XCTAssertTrue(fixture.service.uploads.isEmpty)
            XCTAssertTrue(fixture.service.transcriptions.isEmpty)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testMismatchedUploadOrTranscriptionIsRejectedWithoutPollutingHistory() async throws {
        let mismatches = [modelRecording(lessonId: "11"), modelRecording(version: 4), modelRecording(index: 2)]
        for mismatched in mismatches {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.recordDraft()
            fixture.service.uploadHandler = { _ in mismatched }
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .failed)
            XCTAssertNil(fixture.model.result)
            XCTAssertTrue(fixture.model.history.isEmpty)
            XCTAssertTrue(fixture.service.transcriptions.isEmpty)
        }
        for mismatched in mismatches + [modelRecording(id: "100", status: "COMPLETED", transcript: "Other.")] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.recordDraft()
            fixture.service.transcribeHandler = { _ in mismatched }
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, .failed)
            XCTAssertEqual(fixture.model.result?.id, "99")
            XCTAssertEqual(fixture.model.result?.status, "UPLOADED")
            XCTAssertEqual(fixture.model.history.map(\.id), ["99"])
            XCTAssertEqual(fixture.model.history.first?.status, "UPLOADED")
        }
    }

    func testCompletedRequiresNonNilTranscriptButAcceptsEmptyTranscript() async throws {
        // nil 表示响应缺少转写内容，空字符串则是服务端明确返回了空结果。
        for transcript in [nil, ""] as [String?] {
            let fixture = try SpeakingModelFixture()
            defer { fixture.cleanup() }
            await fixture.ready()
            await fixture.recordDraft()
            fixture.service.transcribeHandler = { _ in modelRecording(status: "COMPLETED", transcript: transcript) }
            await fixture.model.submit()
            XCTAssertEqual(fixture.model.phase, transcript == nil ? .failed : .done)
            XCTAssertEqual(fixture.service.transcriptions.count, 1)
            XCTAssertTrue(fixture.service.historyLessons.isEmpty)
        }
    }
}

private enum SpeakingModelError: Error { case simulated }

/// 单次使用的异步闸门：expectation 通知测试“已经进入”，continuation 决定何时返回。
/// 不使用 sleep 或轮询；先缓存 resolve 的结果也能应对测试超时后任务才开始的情况。
@MainActor
private final class SpeakingModelGate<Value> {
    let entered: XCTestExpectation
    private var continuation: CheckedContinuation<Value, Error>?
    private var resolution: Result<Value, Error>?
    private var didEnter = false

    init(_ description: String) {
        entered = XCTestExpectation(description: description)
        entered.assertForOverFulfill = true
    }

    func wait() async throws -> Value {
        guard !didEnter else {
            XCTFail("单次闸门被重复调用，通常表示生产代码重复发起了同一操作")
            throw SpeakingModelError.simulated
        }
        didEnter = true
        entered.fulfill()
        if let resolution = resolution { return try resolution.get() }
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }

    func resolve(_ result: Result<Value, Error>) {
        guard resolution == nil else {
            XCTFail("同一个 continuation 只能恢复一次")
            return
        }
        resolution = result
        let pending = continuation
        continuation = nil
        pending?.resume(with: result)
    }
}

/// 每个测试独占目录，重录时生成不同文件；defer cleanup 即使断言失败也会清理目录。
@MainActor
private final class SpeakingModelFixture {
    let directory: URL
    let device: SpeakingModelDevice
    let service: SpeakingModelService
    let model: LessonSpeakingModel
    let first = SpeakingTarget(contentVersion: 3, sentenceIndex: 1, text: "Hello, world.")
    let second = SpeakingTarget(contentVersion: 3, sentenceIndex: 2, text: "Another sentence.")

    init(pollLimit: Int = 3, wait: @escaping () async throws -> Void = {}) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SpeakingModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        device = SpeakingModelDevice(directory: directory)
        service = SpeakingModelService()
        model = LessonSpeakingModel(lessonId: "10", service: service, recorder: device, pollLimit: pollLimit, wait: wait)
    }

    func ready() async {
        model.select(first)
        await model.refreshCapability()
    }

    func recordDraft() async {
        await model.startRecording()
        device.onUpdate?(1.5, 0.5)
        model.stopRecording()
    }

    func cleanup() {
        model.close()
        try? FileManager.default.removeItem(at: directory)
    }
}

/// stop 只模拟设备返回成功或抛错，不调用 AVAudioFile；测试文件无需是可播放的真实音频。
@MainActor
private final class SpeakingModelDevice: LessonRecordingDevice {
    static let audioBytes = Data([0x00, 0xFF, 0x41, 0x80])
    var onUpdate: ((TimeInterval, Float) -> Void)?
    var onPlaybackFinished: (() -> Void)?
    var onFailure: ((String) -> Void)?
    var permission = true
    var permissionHandler: (() async -> Bool)?
    var startError: Error?
    var stopError: Error?
    var playError: Error?
    private(set) var permissionCalls = 0
    private(set) var startCalls = 0
    private(set) var stopCalls = 0
    private(set) var stopPlaybackCalls = 0
    private(set) var playedURLs: [URL] = []
    private let directory: URL

    init(directory: URL) { self.directory = directory }

    func requestPermission() async -> Bool {
        permissionCalls += 1
        if let permissionHandler = permissionHandler { return await permissionHandler() }
        return permission
    }

    func start() throws -> URL {
        startCalls += 1
        if let startError = startError { throw startError }
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        try Self.audioBytes.write(to: url)
        return url
    }

    func stop() throws {
        stopCalls += 1
        if let stopError = stopError { throw stopError }
    }

    func play(url: URL) throws {
        playedURLs.append(url)
        if let playError = playError { throw playError }
    }

    func stopPlayback() { stopPlaybackCalls += 1 }
}

/// 保存调用参数和读取到的文件字节，让测试能核对真正上传的是哪份草稿、使用哪个幂等键。
@MainActor
private final class SpeakingModelService: LessonSpeakingServing {
    struct UploadCall {
        let lessonId: String
        let target: SpeakingTarget
        let fileURL: URL
        let durationMs: Int
        let idempotencyKey: UUID
        let bytes: Data
    }

    var capabilityValue = modelCapabilities()
    var capabilityHandler: (() async throws -> SpeakingCapabilities)?
    var historyHandler: ((String) async throws -> [LessonRecording])?
    var uploadHandler: ((UploadCall) async throws -> LessonRecording)?
    var transcribeHandler: ((String) async throws -> LessonRecording)?
    private(set) var capabilityCalls = 0
    private(set) var historyLessons: [String] = []
    private(set) var uploads: [UploadCall] = []
    private(set) var transcriptions: [String] = []
    private(set) var events: [String] = []

    func capabilities() async throws -> SpeakingCapabilities {
        capabilityCalls += 1
        events.append("capabilities")
        if let capabilityHandler = capabilityHandler { return try await capabilityHandler() }
        return capabilityValue
    }

    func recordings(lessonId: String) async throws -> [LessonRecording] {
        historyLessons.append(lessonId)
        events.append("recordings")
        if let historyHandler = historyHandler { return try await historyHandler(lessonId) }
        return []
    }

    func upload(lessonId: String, target: SpeakingTarget, fileURL: URL,
                durationMs: Int, idempotencyKey: UUID) async throws -> LessonRecording {
        let call = UploadCall(lessonId: lessonId, target: target, fileURL: fileURL,
                              durationMs: durationMs, idempotencyKey: idempotencyKey,
                              bytes: try Data(contentsOf: fileURL))
        uploads.append(call)
        events.append("upload")
        if let uploadHandler = uploadHandler { return try await uploadHandler(call) }
        return modelRecording()
    }

    func transcribe(recordingId: String) async throws -> LessonRecording {
        transcriptions.append(recordingId)
        events.append("transcribe")
        if let transcribeHandler = transcribeHandler { return try await transcribeHandler(recordingId) }
        return modelRecording(status: "COMPLETED", transcript: "Hello, world.")
    }
}

/// 使用实际 DTO 的成员初始化器，字段变更会使测试编译报错，避免夹具悄悄偏离 API。
private func modelCapabilities(available: Bool = true, bytes: Int = 10 * 1_024 * 1_024,
                               duration: Int = 120_000) -> SpeakingCapabilities {
    SpeakingCapabilities(transcriptionAvailable: available, maxRecordingBytes: bytes, maxDurationMs: duration,
                         scoringMethod: "WORD_EDIT_DISTANCE_V1", scoreNotice: "仅比较转写文本与参考句的词序，不是发音评分")
}

private func modelRecording(id: String = "99", lessonId: String = "10", version: Int = 3, index: Int = 1,
                            status: String = "UPLOADED", transcript: String? = nil) -> LessonRecording {
    LessonRecording(id: id, lessonId: lessonId, contentVersion: version, sentenceIndex: index,
                    expectedText: "Hello, world.", mediaUrl: "/api/v1/media/\(id)/content",
                    contentType: "audio/mp4", sizeBytes: 4, durationMs: 1_500, selfRating: nil,
                    transcript: transcript, score: nil, status: status, scoringMethod: "WORD_EDIT_DISTANCE_V1",
                    scoreNotice: "仅比较转写文本与参考句的词序，不是发音评分", createdAt: "2026-12-06T12:00:00Z")
}

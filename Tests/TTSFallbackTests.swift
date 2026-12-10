import Foundation
import XCTest
@testable import EnglishLearning

/// 通过假的远端与本地句柄驱动真实回落状态机，不依赖网络、账号或模拟器的语音资源。
@MainActor
final class TTSFallbackTests: XCTestCase {
    func testFailureClassificationKeepsAuthenticationAndCancellationOutOfFallback() {
        let cases: [(Error, TTSFailure)] = [
            (CancellationError(), .cancelled),
            (URLError(.cancelled), .cancelled),
            (APIError.network(URLError(.cancelled)), .cancelled),
            (APIError.http(statusCode: 401, code: nil, message: "private"), .unauthorized),
            (APIError.http(statusCode: 403, code: nil, message: "private"), .unauthorized),
            (APIError.http(statusCode: 503, code: nil, message: "private"), .service),
            (APIError.http(statusCode: 429, code: nil, message: nil), .service),
            (APIError.network(URLError(.notConnectedToInternet)), .network),
            (APIError.network(URLError(.timedOut)), .timeout),
            (APIError.invalidResponse, .audio),
            (TTSFailure.notConfigured, .notConfigured)
        ]
        for (error, expected) in cases {
            let failure = TTSFailure.classify(error)
            XCTAssertEqual(failure, expected)
            XCTAssertEqual(failure.allowsFallback, expected != .cancelled && expected != .unauthorized)
            XCTAssertFalse(failure.notice?.contains("private") ?? false)
        }
    }

    func testUnconfiguredAndFailedStatusAllowLocalReadingAndShowNotice() async throws {
        for failure in [nil, TTSFailure.network, .timeout, .service] {
            let factory = FallbackTestFactory()
            let provider = factory.provider(status: {
                if let failure = failure { throw failure }
                return false
            })
            let model = ChatReadingModel(provider: provider)
            await model.refreshCapability()
            XCTAssertTrue(model.configured)
            XCTAssertTrue(model.canRead)
            XCTAssertEqual(model.notice, (failure ?? .notConfigured).notice)
            model.start(turnID: "local", text: "One. Two. Three. Four.", final: true, lookAhead: true)
            XCTAssertTrue(factory.remoteGroups.isEmpty)
            XCTAssertEqual(factory.localGroups.map(\.playCount), [1, 0])
            XCTAssertEqual(model.notice, (failure ?? .notConfigured).notice)
            factory.localGroups[0].done()
            XCTAssertEqual(factory.localGroups.map(\.playCount), [1, 1])
            factory.localGroups[1].done()
            XCTAssertFalse(model.isReading)
            XCTAssertTrue(factory.localGroups.allSatisfy { $0.disposeCount == 1 })
        }
    }

    func testCurrentAndPrefetchedFailuresKeepOrderAndIgnoreRetiredRemoteEvents() async throws {
        for failingIndex in [0, 1] {
            let factory = FallbackTestFactory()
            let model = ChatReadingModel(provider: factory.provider())
            await model.refreshCapability()
            model.start(turnID: "reply", text: "One. Two. Three. Four.", final: true, lookAhead: false)
            let remote = factory.remoteGroups[failingIndex]
            remote.failed(.service)
            let local = try XCTUnwrap(factory.localGroups.first)
            XCTAssertEqual(local.text, failingIndex == 0 ? "One. Two." : "Three. Four.")
            XCTAssertEqual(local.playCount, failingIndex == 0 ? 1 : 0)
            XCTAssertEqual(remote.disposeCount, 1)
            // 被替换的远端即使迟到报告完成，也不能跳过回落组或启动下一句。
            remote.done()
            remote.failed(.unauthorized)
            XCTAssertTrue(model.isReading)
            if failingIndex == 0 {
                XCTAssertEqual(factory.remoteGroups[1].playCount, 0)
                local.done()
                XCTAssertEqual(factory.remoteGroups[1].playCount, 1)
                factory.remoteGroups[1].done()
            } else {
                XCTAssertNil(model.notice, "预取失败还未出声，不能提前说已经切换朗读")
                factory.remoteGroups[0].done()
                XCTAssertEqual(local.playCount, 1)
                local.done()
            }
            XCTAssertFalse(model.isReading)
            XCTAssertEqual(model.notice, TTSFailure.service.notice)
        }
    }

    func testSynchronousRemoteFailureDoesNotOverwriteLocalHandle() async {
        let factory = FallbackTestFactory()
        factory.synchronousRemoteFailure = .audio
        let model = ChatReadingModel(provider: factory.provider())
        await model.refreshCapability()
        model.start(turnID: "sync", text: "Hello.", final: true, lookAhead: false)
        XCTAssertEqual(factory.remoteGroups.first?.disposeCount, 1)
        XCTAssertEqual(factory.remoteGroups.first?.playCount, 0)
        XCTAssertEqual(factory.localGroups.first?.playCount, 1)
        XCTAssertTrue(model.isReading)
        factory.localGroups.first?.done()
        XCTAssertFalse(model.isReading)
    }

    func testLocalFailureStopsBothGroupsWithoutRetryLoopOrFalseFallbackNotice() async {
        for synchronous in [false, true] {
            let factory = FallbackTestFactory()
            factory.synchronousLocalFailure = synchronous
            let model = ChatReadingModel(provider: factory.provider(status: { false }))
            await model.refreshCapability()
            model.start(turnID: "failed", text: "One. Two. Three. Four.", final: true, lookAhead: false)
            if !synchronous { factory.localGroups.first?.failed(.localAudio) }
            XCTAssertFalse(model.isReading)
            XCTAssertEqual(model.notice, TTSFailure.localAudio.notice)
            XCTAssertTrue(factory.remoteGroups.isEmpty)
            XCTAssertTrue(factory.localGroups.allSatisfy { $0.disposeCount == 1 })
        }
    }

    func testAuthenticationAndCancellationNeverStartLocalSpeech() async {
        for failure in [TTSFailure.unauthorized, .cancelled] {
            let factory = FallbackTestFactory()
            let model = ChatReadingModel(provider: factory.provider())
            await model.refreshCapability()
            model.start(turnID: "private", text: "One. Two. Three. Four.", final: true, lookAhead: false)
            factory.remoteGroups.first?.failed(failure)
            XCTAssertTrue(factory.localGroups.isEmpty)
            XCTAssertFalse(model.isReading)
            XCTAssertEqual(model.notice, failure.notice)
            if failure == .unauthorized { XCTAssertFalse(model.canRead) }
            XCTAssertTrue(factory.remoteGroups.allSatisfy { $0.disposeCount == 1 })
        }
    }

    func testStopAndDeactivateCancelLocalAndIgnoreLateCallbacks() async {
        for deactivate in [false, true] {
            let factory = FallbackTestFactory()
            let model = ChatReadingModel(provider: factory.provider(status: { false }))
            await model.refreshCapability()
            model.start(turnID: "old", text: "One. Two. Three. Four.", final: true, lookAhead: false)
            let notice = model.notice
            if deactivate { model.deactivate() } else { model.stop() }
            for group in factory.localGroups {
                group.started()
                group.done()
                group.failed(.localAudio)
            }
            XCTAssertFalse(model.isReading)
            XCTAssertEqual(model.notice, notice)
            XCTAssertEqual(factory.localGroups.map(\.playCount), [1, 0])
            XCTAssertTrue(factory.localGroups.allSatisfy { $0.disposeCount == 1 })
            if deactivate { XCTAssertFalse(model.canRead) }
        }
    }

    func testLessonFallbackPreservesSentenceHighlightAndCompletion() async throws {
        let factory = FallbackTestFactory()
        let model = TTSReadingModel(provider: factory.provider())
        await model.refreshCapability()
        model.read(sentences: [(index: 4, text: "One."), (index: 9, text: "Two.")], lookAhead: false)
        factory.remoteGroups[0].failed(.network)
        let local = try XCTUnwrap(factory.localGroups.first)
        XCTAssertNil(model.currentSentenceIndex)
        local.started()
        XCTAssertEqual(model.currentSentenceIndex, 4)
        local.done()
        XCTAssertNil(model.currentSentenceIndex)
        factory.remoteGroups[1].started()
        XCTAssertEqual(model.currentSentenceIndex, 9)
        factory.remoteGroups[1].done()
        XCTAssertFalse(model.isReading)
        XCTAssertEqual(model.notice, TTSFailure.network.notice)
    }

    func testCapabilityQueryDoesNotStopEarlyLocalPlaybackOrEraseFallbackNotice() async {
        let entered = expectation(description: "能力查询挂起")
        let gate = FallbackCapabilityGate(entered: entered)
        let factory = FallbackTestFactory()
        let model = ChatReadingModel(provider: factory.provider(status: { await gate.wait() }))
        XCTAssertTrue(model.canRead, "生产入口不必等网络才能播放")
        model.start(turnID: "early", text: "One. Two.", final: true, lookAhead: false)
        let notice = model.notice
        let task = Task { await model.refreshCapability() }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(model.isReading)
        XCTAssertEqual(factory.localGroups.first?.disposeCount, 0)
        gate.resolve(true)
        await task.value
        XCTAssertTrue(model.isReading)
        XCTAssertEqual(model.notice, notice)
        model.stop()
    }

    func testLateCapabilityCannotReenablePageOrOverwriteNewerProviderChoice() async {
        let entered = expectation(description: "旧能力查询挂起")
        let gate = FallbackCapabilityGate(entered: entered)
        let factory = FallbackTestFactory()
        var calls = 0
        let model = ChatReadingModel(provider: factory.provider(status: {
            calls += 1
            if calls == 1 { return await gate.wait() }
            return false
        }))
        let old = Task { await model.refreshCapability() }
        await fulfillment(of: [entered], timeout: 2)
        model.deactivate()
        await model.refreshCapability()
        gate.resolve(true)
        await old.value
        model.start(turnID: "new", text: "Hello.", final: true, lookAhead: false)
        XCTAssertTrue(factory.remoteGroups.isEmpty, "旧查询不能把最新的本地模式切回远端")
        XCTAssertEqual(factory.localGroups.first?.playCount, 1)
        model.deactivate()
        XCTAssertFalse(model.canRead)
    }

    func testUnauthorizedCapabilityStopsAlreadyPlayingLocalSpeech() async {
        let factory = FallbackTestFactory()
        let model = ChatReadingModel(provider: factory.provider(status: { throw TTSFailure.unauthorized }))
        model.start(turnID: "early", text: "Hello.", final: true, lookAhead: false)
        await model.refreshCapability()
        XCTAssertFalse(model.canRead)
        XCTAssertFalse(model.isReading)
        XCTAssertEqual(factory.localGroups.first?.disposeCount, 1)
        XCTAssertEqual(model.notice, TTSFailure.unauthorized.notice)
    }
}

/// 保存所有旧句柄，故意允许测试重放已经被释放的回调，以验证身份隔离。
@MainActor
private final class FallbackTestFactory {
    var remoteGroups: [FallbackTestGroup] = []
    var localGroups: [FallbackTestGroup] = []
    var synchronousRemoteFailure: TTSFailure?
    var synchronousLocalFailure = false

    func provider(status: @escaping () async throws -> Bool = { true }) -> TTSReadingProvider {
        TTSReadingProvider(status: status, remote: { [self] text, started, done, failed in
            let group = FallbackTestGroup(text: text, started: started, done: done, failed: failed)
            remoteGroups.append(group)
            if let failure = synchronousRemoteFailure { failed(failure) }
            return group
        }, local: { [self] text, started, done, failed in
            let group = FallbackTestGroup(text: text, started: started, done: done, failed: { _ in failed() })
            localGroups.append(group)
            if synchronousLocalFailure { failed() }
            return group
        })
    }
}

@MainActor
private final class FallbackTestGroup: TTSPlaybackGroup {
    let text: String
    let started: () -> Void
    let done: () -> Void
    let failed: (TTSFailure) -> Void
    var playCount = 0
    var disposeCount = 0

    init(text: String, started: @escaping () -> Void, done: @escaping () -> Void,
         failed: @escaping (TTSFailure) -> Void) {
        self.text = text
        self.started = started
        self.done = done
        self.failed = failed
    }

    func play() { playCount += 1 }
    func dispose() { disposeCount += 1 }
}

/// 不用固定 sleep 猜任务时序；由测试决定能力查询何时返回。
@MainActor
private final class FallbackCapabilityGate {
    let entered: XCTestExpectation
    private var continuation: CheckedContinuation<Bool, Never>?
    init(entered: XCTestExpectation) { self.entered = entered }
    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
    }
    func resolve(_ value: Bool) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}

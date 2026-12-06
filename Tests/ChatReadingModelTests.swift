import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class ChatReadingModelTests: XCTestCase {
    func testHistoryGroupsTwoSentencesAndOnlyPreparesCurrentAndNext() async throws {
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.start(turnID: "history", text: "One. Two. Three. Four. Five. Six.", final: true, lookAhead: false)
        defer { model.stop() }
        let expected = ["One. Two.", "Three. Four.", "Five. Six."]
        XCTAssertEqual(factory.groups.map(\.text), Array(expected.prefix(2)))
        XCTAssertEqual(factory.groups.map(\.playCount), [1, 0])
        XCTAssertEqual(model.turnID, "history")

        for index in expected.indices {
            let group = try XCTUnwrap(factory.groups.indices.contains(index) ? factory.groups[index] : nil)
            XCTAssertEqual(group.text, expected[index])
            XCTAssertEqual(group.playCount, 1)
            group.done()
            XCTAssertEqual(group.disposeCount, 1)
            XCTAssertLessThanOrEqual(factory.activeCount, 2)
        }
        XCTAssertEqual(factory.groups.map(\.text), expected)
        XCTAssertEqual(factory.maximumActiveCount, 2)
        XCTAssertEqual(factory.activeCount, 0)
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.turnID)
        XCTAssertNil(model.notice)
        model.append("Ignored. After final.", final: true)
        XCTAssertEqual(factory.groups.count, 3)
    }

    func testExistingFullTextAndLaterDeltasShareOneSplitter() async throws {
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        // 开始时已经有全文前缀；后续片段从半个单词继续，不能重复添加已有全文。
        model.start(turnID: "stream", text: "One. Tw", final: false, lookAhead: false)
        defer { model.stop() }
        XCTAssertTrue(model.isReading)
        XCTAssertTrue(factory.groups.isEmpty)
        model.append("o. Three")
        let first = try XCTUnwrap(factory.groups.first)
        XCTAssertEqual(first.text, "One. Two.")
        XCTAssertEqual(first.playCount, 1)
        first.done()
        XCTAssertTrue(model.isReading, "音频暂时播空，但输入尚未 final，仍须等待后续片段")
        XCTAssertEqual(model.turnID, "stream")
        model.append(" tail", final: true)
        let last = try XCTUnwrap(factory.groups.last)
        XCTAssertEqual(factory.groups.count, 2)
        XCTAssertEqual(last.text, "Three tail")
        XCTAssertEqual(last.playCount, 1)
        last.done()
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.turnID)
    }

    func testEmptyStartWaitsForDeltasAndFinalFlushesShortTail() async throws {
        for lookAhead in [false, true] {
            let factory = ChatReadingTestFactory()
            let model = factory.makeModel()
            await model.refreshCapability()
            model.start(turnID: "empty", text: "", final: false, lookAhead: lookAhead)
            defer { model.stop() }
            XCTAssertTrue(model.isReading)
            XCTAssertEqual(model.turnID, "empty")
            XCTAssertTrue(factory.groups.isEmpty)
            model.append("Hi")
            XCTAssertTrue(factory.groups.isEmpty)
            model.append("", final: true)
            let only = try XCTUnwrap(factory.groups.first)
            XCTAssertEqual(only.text, "Hi")
            XCTAssertEqual(only.playCount, 1, "即使开启前瞻，final 也必须放行唯一的短尾")
            model.append("Ignored", final: true)
            only.done()
            XCTAssertEqual(factory.groups.count, 1)
            XCTAssertEqual(only.disposeCount, 1)
            XCTAssertFalse(model.isReading)
        }
    }

    func testFirstGroupThresholdCountsUnicodeScalarsAndRequiresSentenceBoundary() async {
        for scalarCount in [39, 40] {
            let factory = ChatReadingTestFactory()
            let model = factory.makeModel()
            await model.refreshCapability()
            // e 加组合重音占两个 scalar、一个 Character；防止误用字形数量判断阈值。
            let sentence = String(repeating: "e\u{301}", count: 18) + (scalarCount == 40 ? "abc." : "ab.")
            XCTAssertEqual(sentence.unicodeScalars.count, scalarCount)
            XCTAssertLessThan(sentence.count, 40)
            model.start(turnID: "long", text: sentence, final: false, lookAhead: false)
            XCTAssertTrue(factory.groups.isEmpty, "句末边界尚未确认，达到阈值也不能截断半句")
            model.append(" Next")
            XCTAssertEqual(factory.groups.map(\.text), scalarCount == 40 ? [sentence] : [])
            XCTAssertEqual(factory.groups.map(\.playCount), scalarCount == 40 ? [1] : [])
            model.stop()
        }
    }

    func testLookAheadSnapshotWaitsForSecondGroupWithoutPlayingItEarly() async throws {
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        var preference = true
        model.start(turnID: "ahead", text: "One. Two. Three", final: false, lookAhead: preference)
        defer { model.stop() }
        let first = try XCTUnwrap(factory.groups.first)
        XCTAssertEqual(first.playCount, 0)
        preference = false
        model.append(". Four")
        XCTAssertEqual(factory.groups.count, 1, "下一组仍要等满两句")
        XCTAssertEqual(first.playCount, 0, "页面偏好改变不应改变本轮已保存的前瞻规则")
        model.append(". Tail")
        let second = try XCTUnwrap(factory.groups.last)
        XCTAssertEqual(factory.groups.map(\.text), ["One. Two.", "Three. Four."])
        XCTAssertEqual(factory.groups.map(\.playCount), [1, 0])
        // 假句柄允许错误地提前报告事件，验证预合成组的 done 不会越过播放闸门。
        second.started()
        second.done()
        XCTAssertEqual(second.playCount, 0)
        XCTAssertEqual(second.disposeCount, 0)
        first.done()
        XCTAssertEqual(second.playCount, 1)
        XCTAssertTrue(model.isReading)

        model.start(turnID: "no-ahead", text: "New. Reply. Tail", final: false, lookAhead: preference)
        XCTAssertEqual(second.disposeCount, 1)
        XCTAssertEqual(factory.groups.last?.playCount, 1, "下一轮才采用新的前瞻偏好")
    }

    func testFinalFlushesLookAheadTailAndAllowsSingleGroupHistory() async throws {
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        // 40 scalar 长句已经可以合成，但前瞻仍在等第二组；final 应解除等待。
        let sentence = String(repeating: "a", count: 39) + "."
        model.start(turnID: "ahead", text: sentence + " Next", final: false, lookAhead: true)
        let first = try XCTUnwrap(factory.groups.first)
        XCTAssertEqual(first.playCount, 0)
        model.append("", final: true)
        XCTAssertEqual(factory.groups.map(\.text), [sentence, "Next"])
        XCTAssertEqual(factory.groups.map(\.playCount), [1, 0])
        first.done()
        factory.groups.last?.done()
        XCTAssertFalse(model.isReading)

        // 历史回复只有两句时，没有任何第二组，也必须立即播放并正常结束。
        model.start(turnID: "single", text: "One. Two.", final: true, lookAhead: true)
        XCTAssertEqual(factory.groups.last?.playCount, 1)
        factory.groups.last?.done()
        XCTAssertFalse(model.isReading)
    }

    func testEmptyFinalAndPunctuationOnlyHistoryFinishWithoutPreparing() async {
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.start(turnID: "empty-stream", text: "", final: false, lookAhead: true)
        XCTAssertTrue(model.isReading)
        model.append("", final: true)
        XCTAssertFalse(model.isReading)
        for text in ["", " \n\t", "！？..."] {
            model.start(turnID: "empty-history", text: text, final: true, lookAhead: true)
            XCTAssertFalse(model.isReading)
            XCTAssertNil(model.turnID)
            XCTAssertNil(model.notice)
        }
        XCTAssertTrue(factory.groups.isEmpty)
    }

    func testStopAndDeactivateDisposeBothGroupsAndRejectLateEvents() async {
        for deactivates in [false, true] {
            let factory = ChatReadingTestFactory()
            let model = factory.makeModel()
            await model.refreshCapability()
            model.start(turnID: "old", text: "One. Two. Three. Four. Pending", final: false, lookAhead: true)
            XCTAssertEqual(factory.activeCount, 2)
            // 释放资源本身也可能同步通知失败或完成，模型应先让旧身份失效。
            factory.groups.forEach { $0.emitEventsOnDispose = true }
            if deactivates { model.deactivate() } else { model.stop() }
            model.stop()
            factory.groups.forEach { $0.emitAllEvents() }
            model.append("Late text.", final: true)
            XCTAssertEqual(factory.groups.count, 2)
            XCTAssertTrue(factory.groups.allSatisfy { $0.disposeCount == 1 })
            XCTAssertFalse(model.isReading)
            XCTAssertNil(model.turnID)
            XCTAssertNil(model.notice)
            XCTAssertEqual(model.configured, !deactivates)
        }
    }

    func testNewStartClearsOldTextAndRejectsCallbacksEvenForSameTurnID() async throws {
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.start(turnID: "same", text: "One. Two. Three. Four. Old pending", final: false, lookAhead: false)
        let old = factory.groups
        model.start(turnID: "same", text: "Fresh", final: true, lookAhead: false)
        defer { model.stop() }
        let current = try XCTUnwrap(factory.groups.last)
        old.forEach { $0.emitAllEvents() }
        XCTAssertTrue(old.allSatisfy { $0.disposeCount == 1 })
        XCTAssertEqual(factory.groups.map(\.text), ["One. Two.", "Three. Four.", "Fresh"])
        XCTAssertEqual(current.playCount, 1)
        XCTAssertEqual(current.disposeCount, 0)
        XCTAssertTrue(model.isReading)
        XCTAssertEqual(model.turnID, "same")
        XCTAssertNil(model.notice)
        current.done()
        XCTAssertFalse(model.isReading)
    }

    func testRetiredGroupFailureCannotStopNextGroupInSameRound() async throws {
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.start(turnID: "history", text: "One. Two. Three. Four.", final: true, lookAhead: false)
        let first = try XCTUnwrap(factory.groups.first)
        let second = try XCTUnwrap(factory.groups.last)
        first.emitEventsOnDispose = true
        first.done()
        first.emitAllEvents()
        XCTAssertEqual(second.playCount, 1)
        XCTAssertEqual(second.disposeCount, 0)
        XCTAssertTrue(model.isReading)
        XCTAssertNil(model.notice)
        second.done()
        second.emitAllEvents()
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.turnID)
        XCTAssertNil(model.notice)
        XCTAssertEqual(factory.activeCount, 0)
    }

    func testFailureOfCurrentOrPrefetchedGroupStopsEntireRound() async {
        for failingIndex in [0, 1] {
            let factory = ChatReadingTestFactory()
            let model = factory.makeModel()
            await model.refreshCapability()
            model.start(turnID: "failed", text: "One. Two. Three. Four. Five. Six.", final: true, lookAhead: false)
            XCTAssertEqual(factory.groups.count, 2)
            factory.groups[failingIndex].failed()
            XCTAssertFalse(model.isReading)
            XCTAssertNil(model.turnID)
            XCTAssertNotNil(model.notice)
            XCTAssertEqual(factory.activeCount, 0)
            XCTAssertTrue(factory.groups.allSatisfy { $0.disposeCount == 1 })
            factory.groups.forEach { $0.emitAllEvents() }
            model.append("Ignored.", final: true)
            XCTAssertEqual(factory.groups.count, 2)
        }
    }

    func testSynchronousPrepareFailureDisposesReturnedHandleAndAllowsRestart() async {
        for failingIndex in [0, 1] {
            let factory = ChatReadingTestFactory()
            factory.synchronousFailureIndex = failingIndex
            let model = factory.makeModel()
            await model.refreshCapability()
            model.start(turnID: "failed", text: "One. Two. Three. Four. Five. Six.", final: true, lookAhead: false)
            let failedGroups = factory.groups
            XCTAssertEqual(failedGroups.count, failingIndex + 1)
            XCTAssertTrue(failedGroups.allSatisfy { $0.disposeCount == 1 })
            XCTAssertTrue(failedGroups.allSatisfy { $0.playCount == 0 })
            XCTAssertEqual(factory.activeCount, 0, "工厂返回前触发 stop 的句柄也必须补充释放")
            XCTAssertFalse(model.isReading)
            XCTAssertNil(model.turnID)
            XCTAssertNotNil(model.notice)

            factory.synchronousFailureIndex = nil
            model.start(turnID: "retry", text: "Retry", final: true, lookAhead: false)
            failedGroups.forEach { $0.emitAllEvents() }
            XCTAssertTrue(model.isReading)
            XCTAssertEqual(model.turnID, "retry")
            XCTAssertNil(model.notice)
            XCTAssertEqual(factory.groups.last?.playCount, 1)
            factory.groups.last?.done()
            XCTAssertEqual(factory.activeCount, 0)
            XCTAssertFalse(model.isReading)
        }
    }

    func testUnavailableOrFailedCapabilityNeverPreparesAudio() async {
        for throwsError in [false, true] {
            let factory = ChatReadingTestFactory()
            let model = factory.makeModel(status: {
                if throwsError { throw URLError(.notConnectedToInternet) }
                return false
            })
            model.start(turnID: "unchecked", text: "Hello", final: true, lookAhead: false)
            XCTAssertTrue(factory.groups.isEmpty)
            await model.refreshCapability()
            XCTAssertFalse(model.configured)
            XCTAssertFalse(model.isChecking)
            XCTAssertNotNil(model.notice)
            model.start(turnID: "unavailable", text: "One. Two.", final: true, lookAhead: true)
            model.append("More", final: true)
            XCTAssertTrue(factory.groups.isEmpty)
            XCTAssertFalse(model.isReading)
            XCTAssertNil(model.turnID)
        }
    }

    func testDeactivateRejectsCapabilityResponseAfterPageExit() async {
        let entered = expectation(description: "能力查询已挂起")
        let gate = ChatReadingCapabilityGate(entered: entered)
        let factory = ChatReadingTestFactory()
        let model = factory.makeModel(status: { await gate.wait() })
        let refresh = Task { await model.refreshCapability() }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(model.isChecking)
        model.deactivate()
        gate.resolve(true)
        await refresh.value
        XCTAssertFalse(model.configured)
        XCTAssertFalse(model.isChecking)
        model.start(turnID: "hidden", text: "Hello", final: true, lookAhead: false)
        XCTAssertTrue(factory.groups.isEmpty)
    }

    func testNewestCapabilityResponseWinsAndRefreshStopsReading() async {
        let entered = expectation(description: "旧查询已挂起")
        let gate = ChatReadingCapabilityGate(entered: entered)
        let factory = ChatReadingTestFactory()
        var calls = 0
        let model = factory.makeModel(status: {
            calls += 1
            if calls == 2 { return await gate.wait() }
            return calls == 1
        })
        await model.refreshCapability()
        model.start(turnID: "active", text: "One. Two. Three. Four.", final: true, lookAhead: false)
        let oldRefresh = Task { await model.refreshCapability() }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(model.isChecking)
        XCTAssertFalse(model.configured)
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.turnID)
        XCTAssertEqual(factory.activeCount, 0)
        await model.refreshCapability()
        let currentNotice = model.notice
        XCTAssertNotNil(currentNotice)
        gate.resolve(true)
        await oldRefresh.value
        XCTAssertFalse(model.configured, "旧查询返回 true 也不能覆盖最新查询的 false")
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(model.notice, currentNotice)
    }
}

/// 保存历史句柄便于主动重放迟到事件；活动数量只统计还没释放的模拟资源。
/// 所有回调均由测试直接控制，不接触网络、音频框架或真实等待时钟。
@MainActor
private final class ChatReadingTestFactory {
    private(set) var groups: [ChatReadingTestGroup] = []
    private(set) var maximumActiveCount = 0
    var synchronousFailureIndex: Int?
    var activeCount: Int { groups.filter { $0.disposeCount == 0 }.count }

    func makeModel(status: @escaping () async throws -> Bool = { true }) -> ChatReadingModel {
        ChatReadingModel(status: status, prepare: { [self] text, started, done, failed in
            let group = ChatReadingTestGroup(text: text, started: started, done: done, failed: failed)
            groups.append(group)
            maximumActiveCount = max(maximumActiveCount, activeCount)
            // 故意在返回句柄之前报错，重现“队列还没拿到资源就被停止”的清理难点。
            if synchronousFailureIndex == groups.count - 1 { failed() }
            return group
        })
    }
}

/// 不主动过滤重复释放或停止后的回调，让测试能发现模型未正确隔离旧事件的问题。
@MainActor
private final class ChatReadingTestGroup: TTSPlaybackGroup {
    let text: String
    let started: () -> Void
    let done: () -> Void
    let failed: () -> Void
    private(set) var playCount = 0
    private(set) var disposeCount = 0
    var emitEventsOnDispose = false

    init(text: String, started: @escaping () -> Void, done: @escaping () -> Void, failed: @escaping () -> Void) {
        self.text = text
        self.started = started
        self.done = done
        self.failed = failed
    }

    func play() { playCount += 1 }

    func dispose() {
        disposeCount += 1
        if emitEventsOnDispose { emitAllEvents() }
    }

    func emitAllEvents() {
        started()
        done()
        failed()
    }
}

/// 用 continuation 精确控制能力查询的返回时机，模拟不配合取消的旧请求。
@MainActor
private final class ChatReadingCapabilityGate {
    private let entered: XCTestExpectation
    private var continuation: CheckedContinuation<Bool, Never>?

    init(entered: XCTestExpectation) { self.entered = entered }

    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
    }

    func resolve(_ configured: Bool) {
        let waiting = continuation
        continuation = nil
        waiting?.resume(returning: configured)
    }
}

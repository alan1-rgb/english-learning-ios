import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class TTSReadingModelTests: XCTestCase {
    func testEachLessonRowIsOneGroupWithAtMostCurrentAndNext() async throws {
        let factory = ReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        let rows = ["One. Still the first row!", "Two.", "Three.", "Four."]
        model.read(sentences: rows.enumerated().map { (index: $0.offset, text: $0.element) }, lookAhead: false)
        defer { model.stop() }
        XCTAssertEqual(factory.groups.map(\.text), Array(rows.prefix(2)))
        XCTAssertEqual(factory.activeCount, 2)
        XCTAssertEqual(factory.groups.map(\.playCount), [1, 0])
        XCTAssertNil(model.currentSentenceIndex)

        for index in rows.indices {
            let group = try XCTUnwrap(factory.groups.indices.contains(index) ? factory.groups[index] : nil)
            XCTAssertEqual(group.text, rows[index], "一行里含多处标点也不能拆成多个课文请求")
            XCTAssertEqual(group.playCount, 1)
            group.started()
            XCTAssertEqual(model.currentSentenceIndex, index)
            group.done()
            XCTAssertTrue(group.disposed)
            XCTAssertLessThanOrEqual(factory.activeCount, 2)
        }
        XCTAssertEqual(factory.groups.map(\.text), rows)
        XCTAssertEqual(factory.maximumActiveCount, 2)
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.currentSentenceIndex)
        XCTAssertEqual(factory.activeCount, 0)
    }

    func testHighlightWaitsForStartedAndRejectsNextAndRetiredCurrentEvents() async throws {
        let factory = ReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.read(sentences: [(index: 4, text: "Repeated."), (index: 9, text: "Repeated.")], lookAhead: false)
        defer { model.stop() }
        let first = try XCTUnwrap(factory.groups.first)
        let second = try XCTUnwrap(factory.groups.last)
        XCTAssertEqual(factory.groups.count, 2)
        XCTAssertNil(model.currentSentenceIndex, "prepare/play 都不是实际出声事件")
        // 故意绕过假播放器的播放状态，验证模型自己会拒绝预合成组的迟到或错误事件。
        second.started()
        second.done()
        XCTAssertNil(model.currentSentenceIndex)
        XCTAssertEqual(second.playCount, 0)
        XCTAssertTrue(model.isReading)
        first.started()
        XCTAssertEqual(model.currentSentenceIndex, 4)
        second.started()
        XCTAssertEqual(model.currentSentenceIndex, 4)
        first.done()
        XCTAssertEqual(second.playCount, 1)
        XCTAssertNil(model.currentSentenceIndex, "组间等待音频时不高亮已经播完的句子")
        second.started()
        XCTAssertEqual(model.currentSentenceIndex, 9)
        first.started()
        first.done()
        // 已释放组的错误也可能排在系统事件队列里，不能误停同轮的下一句。
        first.failed()
        XCTAssertEqual(model.currentSentenceIndex, 9, "同轮已退出的组也不能抢回高亮")
        XCTAssertNil(model.notice)
        XCTAssertTrue(model.isReading)
        second.done()
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.currentSentenceIndex)
    }

    func testStartingAnotherSentenceRejectsAllCallbacksFromPreviousRead() async throws {
        let factory = ReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.read(sentences: [(index: 0, text: "Old."), (index: 1, text: "Old next.")], lookAhead: false)
        let old = factory.groups
        old.first?.started()
        model.read(sentences: [(index: 7, text: "New.")], lookAhead: false)
        defer { model.stop() }
        let current = try XCTUnwrap(factory.groups.last)
        XCTAssertTrue(old.allSatisfy(\.disposed))
        XCTAssertNil(model.currentSentenceIndex)
        current.started()
        for group in old {
            group.started()
            group.done()
            group.failed()
        }
        XCTAssertEqual(model.currentSentenceIndex, 7)
        XCTAssertTrue(model.isReading)
        XCTAssertNil(model.notice)
        XCTAssertFalse(current.disposed)
        XCTAssertEqual(factory.groups.count, 3)
    }

    func testStopAndDeactivateDisposeBothGroupsAndRejectLateCallbacks() async {
        for deactivates in [false, true] {
            let factory = ReadingTestFactory()
            let model = factory.makeModel()
            await model.refreshCapability()
            var changes: [Int?] = []
            model.onSentenceChange = { changes.append($0) }
            model.read(sentences: [(index: 0, text: "One."), (index: 1, text: "Two.")], lookAhead: true)
            factory.groups.first?.started()
            XCTAssertEqual(model.currentSentenceIndex, 0)
            if deactivates { model.deactivate() } else { model.stop() }
            let changesAfterStop = changes
            for group in factory.groups {
                group.started()
                group.done()
                group.failed()
            }
            XCTAssertEqual(factory.groups.count, 2)
            XCTAssertTrue(factory.groups.allSatisfy(\.disposed))
            XCTAssertEqual(changes, changesAfterStop, "停止后不能再向页面发布旧句子")
            XCTAssertEqual(changes, [0, nil])
            XCTAssertFalse(model.isReading)
            XCTAssertNil(model.currentSentenceIndex)
            XCTAssertNil(model.notice)
            XCTAssertEqual(model.configured, !deactivates)
        }
    }

    func testUnconfiguredCapabilityNeverPreparesAudio() async {
        let factory = ReadingTestFactory()
        let model = factory.makeModel(status: { false })
        await model.refreshCapability()
        XCTAssertFalse(model.configured)
        XCTAssertFalse(model.isChecking)
        XCTAssertNotNil(model.notice)
        model.read(sentences: [(index: 0, text: "Unavailable.")], lookAhead: true)
        XCTAssertTrue(factory.groups.isEmpty)
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.currentSentenceIndex)
        XCTAssertNotNil(model.notice)
    }

    func testCapabilityErrorLeavesReadingUnavailable() async {
        let factory = ReadingTestFactory()
        let model = factory.makeModel(status: { throw URLError(.notConnectedToInternet) })
        await model.refreshCapability()
        XCTAssertFalse(model.configured)
        XCTAssertFalse(model.isChecking)
        XCTAssertNotNil(model.notice)
        model.read(sentences: [(index: 0, text: "Offline.")], lookAhead: false)
        XCTAssertTrue(factory.groups.isEmpty)
    }

    func testDeactivateRejectsCapabilityResponseThatArrivesAfterPageExit() async {
        let entered = expectation(description: "能力查询已挂起")
        let gate = ReadingCapabilityGate(entered: entered)
        let factory = ReadingTestFactory()
        let model = factory.makeModel(status: { await gate.wait() })
        let refresh = Task { await model.refreshCapability() }
        await fulfillment(of: [entered], timeout: 2)
        XCTAssertTrue(model.isChecking)
        model.deactivate()
        // 模拟不配合取消的远端查询；只能靠 capabilityGeneration 拒绝旧响应。
        gate.resolve(true)
        await refresh.value
        XCTAssertFalse(model.configured)
        XCTAssertFalse(model.isChecking)
        model.read(sentences: [(index: 0, text: "Hidden page.")], lookAhead: false)
        XCTAssertTrue(factory.groups.isEmpty)
    }

    func testNewestCapabilityResponseWinsWhenOldQueryFinishesLast() async {
        let entered = expectation(description: "旧能力查询已开始")
        let oldGate = ReadingCapabilityGate(entered: entered)
        var calls = 0
        let factory = ReadingTestFactory()
        let model = factory.makeModel(status: {
            calls += 1
            if calls == 1 { return await oldGate.wait() }
            return false
        })
        let oldRefresh = Task { await model.refreshCapability() }
        await fulfillment(of: [entered], timeout: 2)
        await model.refreshCapability()
        let currentNotice = model.notice
        XCTAssertFalse(model.configured)
        oldGate.resolve(true)
        await oldRefresh.value
        XCTAssertFalse(model.configured, "旧 true 不能覆盖最新 false")
        XCTAssertFalse(model.isChecking)
        XCTAssertEqual(model.notice, currentNotice)
    }

    func testRefreshingCapabilityStopsExistingReading() async {
        let factory = ReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.read(sentences: [(index: 0, text: "One."), (index: 1, text: "Two.")], lookAhead: true)
        factory.groups.first?.started()
        await model.refreshCapability()
        XCTAssertTrue(factory.groups.allSatisfy(\.disposed))
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.currentSentenceIndex)
        XCTAssertTrue(model.configured)
    }

    func testLookAheadFlushesSingleShortRowAtEOFWithoutDeadlock() async throws {
        let factory = ReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        // 没有第二行，read 的 final 必须放行首组；无需等待任何真实时钟。
        model.read(sentences: [(index: 6, text: "Hi")], lookAhead: true)
        let only = try XCTUnwrap(factory.groups.first)
        XCTAssertEqual(factory.groups.count, 1)
        XCTAssertEqual(only.playCount, 1)
        XCTAssertTrue(model.isReading)
        XCTAssertNil(model.currentSentenceIndex)
        only.started()
        XCTAssertEqual(model.currentSentenceIndex, 6)
        only.done()
        XCTAssertFalse(model.isReading)
        XCTAssertTrue(only.disposed)
    }

    func testBlankRowsKeepOriginalIndicesAndNeverCreateRequests() async throws {
        let factory = ReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.read(sentences: [(index: 0, text: "  "), (index: 1, text: " First. "),
                               (index: 2, text: "\n\t"), (index: 3, text: "Second."),
                               (index: 4, text: "")], lookAhead: true)
        defer { model.stop() }
        XCTAssertEqual(factory.groups.map(\.text), ["First.", "Second."])
        let first = try XCTUnwrap(factory.groups.first)
        let second = try XCTUnwrap(factory.groups.last)
        first.started()
        XCTAssertEqual(model.currentSentenceIndex, 1)
        first.done()
        second.started()
        XCTAssertEqual(model.currentSentenceIndex, 3)
        second.done()
        model.read(sentences: [(index: 10, text: " \n")], lookAhead: true)
        XCTAssertEqual(factory.groups.count, 2)
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.currentSentenceIndex)
    }

    func testGroupFailureStopsCurrentAndNextAndShowsNotice() async {
        let factory = ReadingTestFactory()
        let model = factory.makeModel()
        await model.refreshCapability()
        model.read(sentences: [(index: 0, text: "One."), (index: 1, text: "Two.")], lookAhead: false)
        factory.groups.first?.started()
        factory.groups.last?.failed()
        XCTAssertFalse(model.isReading)
        XCTAssertNil(model.currentSentenceIndex)
        XCTAssertNotNil(model.notice)
        XCTAssertTrue(factory.groups.allSatisfy(\.disposed))
    }

    func testLessonWithoutMediaUsesTTSAndPausedAudioTickCannotOverwriteHighlight() async throws {
        let harness = try lessonHarness()
        let service = lessonsTestService(harness)
        let factory = ReadingTestFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let model = LessonModel(lessonId: "10", service: service, reading: reading)
        await model.activate()
        XCTAssertNil(model.media)
        XCTAssertNil(model.audioErrorMessage)
        XCTAssertFalse(model.isLoadingAudio)
        model.selectSentence(1)
        let group = try XCTUnwrap(factory.groups.first)
        XCTAssertEqual(group.text, "Two.")
        XCTAssertEqual(group.playCount, 1)
        group.started()
        XCTAssertEqual(model.highlightedSentenceIndex, 1)
        let oldPosition = model.positionMs
        // 0ms 属于第一句；暂停播放器的迟到 tick 不应把第二句 TTS 高亮改回去。
        model.updatePlaybackPosition(0)
        XCTAssertEqual(model.highlightedSentenceIndex, 1)
        XCTAssertEqual(model.currentSentenceIndex, 1)
        XCTAssertEqual(model.positionMs, oldPosition)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertTrue(group.disposed)
        XCTAssertFalse(reading.configured)
        XCTAssertFalse(reading.isReading)
        let highlightAfterExit = model.highlightedSentenceIndex
        group.started()
        group.done()
        group.failed()
        // 已退出的 LessonModel 不再接收阅读状态；断言迟到事件不能改变退出时的页面快照。
        XCTAssertEqual(model.highlightedSentenceIndex, highlightAfterExit)
        XCTAssertNil(reading.currentSentenceIndex)
    }

    func testSpeakingAudioCallbackFollowsActiveEntranceInsteadOfLastConstructedPage() async throws {
        let harness = try lessonHarness()
        let service = lessonsTestService(harness)
        let factory = ReadingTestFactory()
        let reading = factory.makeModel()
        let tab = LessonModel(lessonId: "10", service: service, reading: reading)
        await tab.activate()
        // 新建另一入口会复用跟读草稿，但不能抢占当前页的音频互斥回调。
        let home = LessonModel(lessonId: "10", service: service)
        XCTAssertTrue(tab.speaking === home.speaking)
        await reading.refreshCapability()
        tab.readAll(lookAhead: false)
        XCTAssertTrue(reading.isReading)
        home.speaking.onWillUseAudio?()
        XCTAssertFalse(reading.isReading)
        await home.activate()
        await tab.activate()
        await reading.refreshCapability()
        tab.readAll(lookAhead: false)
        XCTAssertTrue(reading.isReading)
        tab.speaking.onWillUseAudio?()
        XCTAssertFalse(reading.isReading, "返回旧页面后，跟读必须停止当前页面的朗读")
        tab.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    func testLessonSuspendStopsReadingAndAllowsExplicitRestartBeforeDeactivate() async throws {
        let harness = try lessonHarness()
        let service = lessonsTestService(harness)
        let factory = ReadingTestFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let model = LessonModel(lessonId: "10", service: service, reading: reading)
        await model.activate()
        model.readAll(lookAhead: true)
        XCTAssertEqual(factory.groups.count, 2)
        factory.groups.first?.started()
        model.suspend()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertTrue(factory.groups.allSatisfy(\.disposed))
        XCTAssertFalse(reading.isReading)
        XCTAssertTrue(reading.configured)
        XCTAssertTrue(model.isActive)
        model.selectSentence(0)
        XCTAssertTrue(reading.isReading)
        XCTAssertEqual(factory.groups.count, 3)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertTrue(factory.groups.allSatisfy(\.disposed))
        XCTAssertFalse(reading.isReading)
        XCTAssertFalse(model.isActive)
    }

    func testLessonAutoNextContinuesFromSelectionAndStopsAtEnd() async throws {
        let harness = try lessonHarness()
        let service = lessonsTestService(harness)
        let factory = ReadingTestFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let model = LessonModel(lessonId: "10", service: service, reading: reading)
        await model.activate()
        model.selectSentence(0, lookAhead: true, autoNext: true)
        XCTAssertEqual(factory.groups.map(\.text), ["One.", "Two."])
        let first = try XCTUnwrap(factory.groups.first)
        let second = try XCTUnwrap(factory.groups.last)
        first.started()
        XCTAssertEqual(model.currentSentenceIndex, 0)
        first.done()
        XCTAssertEqual(second.playCount, 1)
        second.started()
        XCTAssertEqual(model.currentSentenceIndex, 1)
        second.done()
        XCTAssertFalse(reading.isReading, "最后一句结束后不能循环或越界")
        // 从第二句开播必须保留服务端索引 1，不能把截取数组的索引 0 写入进度。
        model.selectSentence(1, autoNext: true)
        let last = try XCTUnwrap(factory.groups.last)
        XCTAssertEqual(factory.groups.count, 3)
        last.started()
        XCTAssertEqual(model.currentSentenceIndex, 1)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    func testLessonSingleSentenceAndStoppingAutoNextNeverStartAnotherGroup() async throws {
        let harness = try lessonHarness()
        let service = lessonsTestService(harness)
        let factory = ReadingTestFactory()
        let reading = factory.makeModel()
        await reading.refreshCapability()
        let model = LessonModel(lessonId: "10", service: service, reading: reading)
        await model.activate()
        model.selectSentence(0, autoNext: false)
        XCTAssertEqual(factory.groups.count, 1)
        let single = try XCTUnwrap(factory.groups.first)
        single.started()
        single.done()
        XCTAssertFalse(reading.isReading)
        XCTAssertEqual(factory.groups.count, 1, "关闭自动下一句时不准备第二句")
        model.selectSentence(0, autoNext: true)
        let oldGroups = Array(factory.groups.suffix(2))
        oldGroups.first?.started()
        // 偏好切换时页面调用 suspend；旧队列即使迟到回调也不能继续播放。
        model.suspend()
        for group in oldGroups { group.done(); group.started() }
        XCTAssertTrue(oldGroups.allSatisfy(\.disposed))
        XCTAssertEqual(oldGroups.last?.playCount, 0)
        XCTAssertFalse(reading.isReading)
        model.selectSentence(1, autoNext: false)
        XCTAssertEqual(factory.groups.last?.text, "Two.")
        XCTAssertEqual(factory.groups.last?.playCount, 1)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    /// 网络夹具只提供课文、无媒体响应和进度保存，不需要构造 AVPlayer 或实际音频文件。
    private func lessonHarness() throws -> NetworkTestHarness {
        try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return MockHTTPResponse(chunks: [Data(#"{"id":"10","courseId":"7","title":"TTS","version":1,"sentences":[{"text":"One.","translation":"一","startMs":0,"endMs":100},{"text":"Two.","translation":"二","startMs":100,"endMs":200}],"progress":null}"#.utf8)])
            case "/api/v1/lessons/10/media", "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            default:
                XCTFail("出现未预期请求：\(request.url?.path ?? "nil")")
                return MockHTTPResponse(statusCode: 500)
            }
        }
    }
}

/// 工厂保留全部历史组，便于主动重放旧事件；activeCount 只统计尚未 dispose 的组。
@MainActor
private final class ReadingTestFactory {
    private(set) var groups: [ReadingTestGroup] = []
    private(set) var maximumActiveCount = 0
    var activeCount: Int { groups.filter { !$0.disposed }.count }

    func makeModel(status: @escaping () async throws -> Bool = { true }) -> TTSReadingModel {
        TTSReadingModel(status: status, prepare: { [self] text, started, done, failed in
            let group = ReadingTestGroup(text: text, started: started, done: done, failed: failed)
            groups.append(group)
            maximumActiveCount = max(maximumActiveCount, activeCount)
            return group
        })
    }
}

/// play 不自动调用 started：只有测试指定的“真正出声”时刻才发布高亮。
/// dispose 故意保留回调，用来模拟已经排入事件队列、无法撤回的异步通知。
@MainActor
private final class ReadingTestGroup: TTSPlaybackGroup {
    let text: String
    let started: () -> Void
    let done: () -> Void
    let failed: () -> Void
    private(set) var playCount = 0
    private(set) var disposed = false

    init(text: String, started: @escaping () -> Void, done: @escaping () -> Void, failed: @escaping () -> Void) {
        self.text = text
        self.started = started
        self.done = done
        self.failed = failed
    }

    func play() { playCount += 1 }
    func dispose() { disposed = true }
}

/// 能力查询故意不响应 Task.cancel；测试必须确认模型会校验返回结果所属的查询代次。
@MainActor
private final class ReadingCapabilityGate {
    private var continuation: CheckedContinuation<Bool, Never>?
    private let entered: XCTestExpectation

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

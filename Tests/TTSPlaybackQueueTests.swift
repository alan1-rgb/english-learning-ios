import XCTest
@testable import EnglishLearning

@MainActor
final class TTSPlaybackQueueTests: XCTestCase {
    func testFirstGroupWaitsForTwoConfirmedSentences() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        queue.append("第一句。")
        queue.append("第二句。")
        XCTAssertTrue(harness.groups.isEmpty, "第二句的尾部标点还需后续正文确认")
        queue.append("第三句")
        XCTAssertEqual(harness.texts.map(\.text), ["第一句。 第二句。"])
        XCTAssertEqual(harness.groups.map(\.playCount), [1])
        queue.append("")
        XCTAssertEqual(harness.groups.map(\.playCount), [1], "空增量不能重复 play")
        queue.stop()
    }

    func testFortyScalarFirstSentenceStartsAloneEvenWithMoreSentences() {
        // 同时排除 UTF-16 计数与 Swift 字形计数：二者在这两组输入上分别会算错。
        for longSentence in [String(repeating: "😀", count: 39) + "。", String(repeating: "e\u{0301}", count: 19) + "x。"] {
            let harness = PlaybackHarness()
            let queue = harness.makeQueue()
            queue.append(longSentence + "第二句。第三句。尾")
            XCTAssertEqual(harness.texts.map(\.sentences), [[longSentence], ["第二句。", "第三句。"]])
            XCTAssertEqual(harness.texts.map(\.sentenceRange), [0..<1, 1..<3])
            XCTAssertEqual(harness.groups.map(\.playCount), [1, 0])
            queue.stop()
        }
        for shortSentence in [String(repeating: "😀", count: 38) + "。", String(repeating: "e\u{0301}", count: 19) + "。"] {
            let harness = PlaybackHarness()
            let queue = harness.makeQueue()
            queue.append(shortSentence + "尾")
            XCTAssertTrue(harness.groups.isEmpty, "39 scalar 的单句不能提前开始")
            queue.stop()
        }
    }

    func testFirstGroupNeverExceedsTwoSentences() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        queue.append("甲。乙。丙。", final: true)
        XCTAssertEqual(harness.texts.map(\.sentences), [["甲。", "乙。"], ["丙。"]])
        XCTAssertEqual(harness.texts.map(\.sentenceRange), [0..<2, 2..<3])
        queue.stop()
    }

    func testLongPartialSentenceCannotTriggerLengthThreshold() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        let partial = String(repeating: "a", count: 80)
        queue.append(partial)
        queue.append("")
        XCTAssertTrue(harness.groups.isEmpty)
        queue.append("", final: true)
        XCTAssertEqual(harness.texts.map(\.text), [partial])
        XCTAssertEqual(harness.groups.map(\.playCount), [1])
        harness.groups[0].complete()
        XCTAssertEqual(harness.finishedCount, 1)
    }

    func testIdleQueueFlushesOneConfirmedSentenceImmediately() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        queue.append("甲。乙。丙。丁")
        XCTAssertEqual(harness.groups.count, 1, "播放期间的下一组仍要等两句")
        harness.groups[0].complete()
        XCTAssertEqual(harness.texts.map(\.text), ["甲。 乙。", "丙。"])
        XCTAssertEqual(harness.groups.map(\.playCount), [1, 1])
        harness.groups[1].complete()
        XCTAssertEqual(harness.finishedCount, 0, "流未 final，暂时空闲不等于整轮结束")
        queue.append("。戊")
        XCTAssertEqual(harness.texts.map(\.text), ["甲。 乙。", "丙。", "丁。"])
        XCTAssertEqual(harness.texts.map(\.sentenceRange), [0..<2, 2..<3, 3..<4])
        XCTAssertEqual(harness.groups[2].playCount, 1)
        queue.stop()
    }

    func testOnlyCurrentAndOneNextArePreparedAndFinishedWaitsForAudio() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        queue.append("一。二。三。四。五。六。七", final: true)
        XCTAssertEqual(harness.groups.count, 2)
        XCTAssertEqual(harness.events, ["prepare0", "return0", "prepare1", "return1", "play0"])
        XCTAssertEqual(harness.finishedCount, 0, "final 只是正文结束，必须等声音播放结束")

        harness.groups[0].complete()
        XCTAssertEqual(harness.groups.count, 3)
        XCTAssertEqual(Array(harness.events.suffix(4)), ["dispose0", "prepare2", "return2", "play1"])
        harness.groups[1].complete()
        XCTAssertEqual(harness.groups.count, 4)
        XCTAssertEqual(harness.texts.map(\.text), ["一。 二。", "三。 四。", "五。 六。", "七"])
        XCTAssertEqual(harness.texts.map(\.sentenceRange), [0..<2, 2..<4, 4..<6, 6..<7])
        harness.groups[2].complete()
        XCTAssertEqual(harness.finishedCount, 0)
        harness.groups[3].complete()
        XCTAssertEqual(harness.finishedCount, 1)
        XCTAssertEqual(harness.maximumLiveGroups, 2, "剩余正文只能缓冲，不能同时合成第三组")
        XCTAssertEqual(harness.groups.map(\.playCount), [1, 1, 1, 1])
        XCTAssertEqual(harness.groups.map(\.disposeCount), [1, 1, 1, 1])
    }

    func testLookAheadWaitsForSecondPreparationOnlyAndOnlyForFirstGroup() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue(lookAhead: true)
        queue.append("一。二。三")
        XCTAssertEqual(harness.groups.count, 1, "首组立即开始合成")
        XCTAssertEqual(harness.groups[0].playCount, 0)
        queue.append("。四")
        XCTAssertEqual(harness.groups.count, 1, "等待前瞻也不是空闲，不能冲刷下一条短句")
        XCTAssertEqual(harness.groups[0].playCount, 0)
        queue.append("。五")
        // mock 没有“下载完成”事件；第二组只要被 prepare，就应开放首组播放闸门。
        XCTAssertEqual(harness.events, ["prepare0", "return0", "prepare1", "return1", "play0"])
        XCTAssertEqual(harness.groups.map(\.playCount), [1, 0])
        queue.append("")
        XCTAssertEqual(harness.groups[0].playCount, 1)
        harness.groups[0].complete()
        XCTAssertEqual(harness.groups[1].playCount, 1, "第二组不需要继续等待第三组")
        queue.stop()
    }

    func testFinalReleasesLookAheadForSingleShortGroupAndLongGroup() {
        for text in ["短句。", String(repeating: "长", count: 39) + "。"] {
            let harness = PlaybackHarness()
            let queue = harness.makeQueue(lookAhead: true)
            queue.append(text)
            queue.append("", final: true)
            XCTAssertEqual(harness.texts.map(\.text), [text])
            XCTAssertEqual(harness.groups.map(\.playCount), [1])
            harness.groups[0].complete()
            XCTAssertEqual(harness.finishedCount, 1)
        }
        // 已经准备好的首组，哪怕 final 没带来下一句，也必须解除前瞻等待。
        let harness = PlaybackHarness()
        let queue = harness.makeQueue(lookAhead: true)
        // 后面的开引号确认前两句边界，但自身只有标点，final 不会生成额外正文。
        queue.append("甲。乙。「")
        XCTAssertEqual(harness.groups.count, 1)
        XCTAssertEqual(harness.groups[0].playCount, 0)
        queue.append("", final: true)
        XCTAssertEqual(harness.groups.map(\.playCount), [1])
        queue.stop()
    }

    func testFinalPreparesShortRemainderWhileCurrentIsPlaying() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        queue.append("甲。乙。尾")
        XCTAssertEqual(harness.groups.count, 1)
        queue.append("部", final: true)
        XCTAssertEqual(harness.texts.map(\.text), ["甲。 乙。", "尾部"])
        XCTAssertEqual(harness.texts[1].sentenceRange, 2..<3)
        XCTAssertEqual(harness.groups[1].playCount, 0)
        harness.groups[0].complete()
        XCTAssertEqual(harness.groups[1].playCount, 1)
        harness.groups[1].complete()
        XCTAssertEqual(harness.finishedCount, 1)
    }

    func testEmptyFinalAndRepeatedFinalFinishOnlyOnce() {
        for text in ["", " \n\t ", "？！ ... ” "] {
            let harness = PlaybackHarness()
            let queue = harness.makeQueue(lookAhead: true)
            queue.append(text, final: true)
            queue.append("新文本", final: true)
            queue.stop()
            XCTAssertTrue(harness.groups.isEmpty)
            XCTAssertEqual(harness.finishedCount, 1)
        }
    }

    func testAppendAfterFinalAndDuplicateDoneAreIgnored() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        queue.append("甲。乙。丙。丁。", final: true)
        queue.append("不应朗读。", final: true)
        harness.groups[0].complete()
        harness.groups[0].complete()
        XCTAssertEqual(harness.groups[1].playCount, 1)
        XCTAssertEqual(harness.groups[1].disposeCount, 0)
        harness.groups[1].complete()
        harness.groups[1].complete()
        queue.append("仍不应朗读。")
        queue.stop()
        XCTAssertEqual(harness.groups.count, 2)
        XCTAssertEqual(harness.finishedCount, 1)
        XCTAssertEqual(harness.groups.map(\.disposeCount), [1, 1])
    }

    func testDoneFromPrefetchedOrWaitingGroupCannotAdvanceQueue() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue(lookAhead: true)
        queue.append("甲。乙。丙")
        harness.groups[0].complete()
        XCTAssertEqual(harness.groups[0].disposeCount, 0, "等待前瞻时尚未播放，done 无效")
        queue.append("。丁。", final: true)
        harness.groups[1].complete()
        XCTAssertEqual(harness.groups[1].disposeCount, 0, "预合成下一组的普通 done 无效")
        harness.groups[0].complete()
        XCTAssertEqual(harness.groups[1].playCount, 1)
        XCTAssertEqual(harness.finishedCount, 0)
        harness.groups[1].complete()
        XCTAssertEqual(harness.finishedCount, 1)
    }

    func testStopDisposesCurrentAndNextOnceAndIgnoresLateCallbacks() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue()
        queue.append("甲。乙。丙。丁。戊。己。", final: true)
        // 清理资源也可能同步上报结束；先把队列置为 stopped 才能防止串播。
        for group in harness.groups { group.onDispose = { [weak group] in group?.complete() } }
        queue.stop()
        queue.stop()
        for group in harness.groups { group.complete() }
        queue.append("迟到正文。", final: true)
        XCTAssertEqual(harness.groups.count, 2)
        XCTAssertEqual(harness.groups.map(\.playCount), [1, 0])
        XCTAssertEqual(harness.groups.map(\.disposeCount), [1, 1])
        XCTAssertEqual(harness.finishedCount, 0, "主动取消不冒充自然结束")
    }

    func testStopWhileWaitingForLookAheadNeverPlays() {
        let harness = PlaybackHarness()
        let queue = harness.makeQueue(lookAhead: true)
        queue.append("甲。乙。尾")
        queue.stop()
        harness.groups[0].complete()
        queue.append("", final: true)
        XCTAssertEqual(harness.groups[0].playCount, 0)
        XCTAssertEqual(harness.groups[0].disposeCount, 1)
        XCTAssertEqual(harness.finishedCount, 0)
    }

    func testOldQueueDoneCannotAffectNewQueue() {
        let old = PlaybackHarness()
        let oldQueue = old.makeQueue()
        oldQueue.append("旧句。", final: true)
        oldQueue.stop()
        let fresh = PlaybackHarness()
        let newQueue = fresh.makeQueue()
        newQueue.append("新句。", final: true)
        old.groups[0].complete()
        XCTAssertEqual(fresh.groups[0].playCount, 1)
        XCTAssertEqual(fresh.groups[0].disposeCount, 0)
        XCTAssertEqual(fresh.finishedCount, 0)
        XCTAssertEqual(fresh.texts[0].sentenceRange, 0..<1, "新一轮重新从零编号")
        fresh.groups[0].complete()
        XCTAssertEqual(fresh.finishedCount, 1)
    }

    func testSynchronousDoneDuringPrepareWaitsForFactoryReturn() {
        let harness = PlaybackHarness()
        harness.onPrepare = { _, group in group.complete() }
        let queue = harness.makeQueue()
        queue.append("甲。乙。丙。丁。", final: true)
        XCTAssertEqual(harness.events, [
            "prepare0", "return0", "prepare1", "return1", "play0", "dispose0",
            "play1", "dispose1", "finished"
        ], "同步 done 必须等工厂返回并经过播放闸门，不能丢失完成或递归推进")
        XCTAssertEqual(harness.finishedCount, 1)
        XCTAssertEqual(harness.maximumPrepareDepth, 1)
    }

    func testSynchronousPlayAndDisposeCallbacksDoNotRecurseOrAdvanceOldGroup() {
        let harness = PlaybackHarness()
        harness.onPrepare = { _, group in
            group.onPlay = { [weak group] in group?.complete() }
            group.onDispose = { [weak group] in group?.complete() }
        }
        let queue = harness.makeQueue()
        // 多组连续同步完成可以暴露递归式 pump：这里还断言下组 play 不嵌套在上组 play 中。
        queue.append(String(repeating: "句子。", count: 200), final: true)
        XCTAssertEqual(harness.groups.count, 100)
        XCTAssertEqual(harness.maximumPlayDepth, 1)
        XCTAssertEqual(harness.maximumLiveGroups, 2)
        XCTAssertTrue(harness.groups.allSatisfy { $0.playCount == 1 && $0.disposeCount == 1 })
        XCTAssertEqual(harness.finishedCount, 1)
    }

    func testStopInsidePrepareDisposesReturnedHandleWithoutPlaying() {
        for stopIndex in [0, 1] {
            let harness = PlaybackHarness()
            var queue: TTSPlaybackQueue!
            harness.onPrepare = { index, group in
                if index == stopIndex {
                    queue.stop()
                    group.complete()
                }
            }
            queue = harness.makeQueue()
            queue.append("甲。乙。丙。丁。", final: true)
            XCTAssertEqual(harness.groups.count, stopIndex + 1)
            XCTAssertTrue(harness.groups.allSatisfy { $0.playCount == 0 && $0.disposeCount == 1 })
            XCTAssertEqual(harness.finishedCount, 0)
            // 解除测试闭包对 queue 的捕获，避免测试装置自身产生循环引用。
            harness.onPrepare = nil
        }
    }

    func testReentrantAppendDuringPrepareKeepsSentenceRangesAndOrder() {
        let harness = PlaybackHarness()
        var queue: TTSPlaybackQueue!
        harness.onPrepare = { index, _ in
            if index == 0 { queue.append("尾。", final: true) }
        }
        queue = harness.makeQueue()
        queue.append("甲。乙。丙")
        XCTAssertEqual(harness.texts.map(\.text), ["甲。 乙。", "丙尾。"])
        XCTAssertEqual(harness.texts.map(\.sentenceRange), [0..<2, 2..<3])
        XCTAssertEqual(harness.maximumPrepareDepth, 1)
        harness.onPrepare = nil
        queue.stop()
    }

    func testGroupDoneDoesNotRetainQueue() {
        let harness = PlaybackHarness()
        var queue: TTSPlaybackQueue? = harness.makeQueue()
        weak var weakQueue = queue
        queue?.append("一句。", final: true)
        queue?.stop()
        queue = nil
        XCTAssertNil(weakQueue, "音频层保留 done 时，也不应反向强持有整条队列")
        harness.groups[0].complete()
        XCTAssertEqual(harness.finishedCount, 0)
    }
}

/// 用显式事件记录验证顺序；不依赖真实网络、声音、时钟或 sleep。
@MainActor
private final class PlaybackHarness {
    var texts: [TTSPlaybackText] = []
    var groups: [MockPlaybackGroup] = []
    var events: [String] = []
    var finishedCount = 0
    var maximumLiveGroups = 0
    var maximumPrepareDepth = 0
    var maximumPlayDepth = 0
    var onPrepare: ((Int, MockPlaybackGroup) -> Void)?
    private var prepareDepth = 0
    private var playDepth = 0

    func makeQueue(lookAhead: Bool = false) -> TTSPlaybackQueue {
        TTSPlaybackQueue(prepare: { [self] text, done in
            let index = groups.count
            texts.append(text)
            let group = MockPlaybackGroup(index: index, done: done)
            group.record = { [weak self] event in self?.events.append(event) }
            group.enterPlay = { [weak self] in
                guard let self = self else { return }
                self.playDepth += 1
                self.maximumPlayDepth = max(self.maximumPlayDepth, self.playDepth)
            }
            group.leavePlay = { [weak self] in
                guard let self = self else { return }
                self.playDepth -= 1
            }
            groups.append(group)
            maximumLiveGroups = max(maximumLiveGroups, groups.filter { $0.disposeCount == 0 }.count)
            prepareDepth += 1
            maximumPrepareDepth = max(maximumPrepareDepth, prepareDepth)
            events.append("prepare\(index)")
            onPrepare?(index, group)
            events.append("return\(index)")
            prepareDepth -= 1
            return group
        }, finished: { [self] in
            finishedCount += 1
            events.append("finished")
        }, lookAhead: lookAhead)
    }
}

@MainActor
private final class MockPlaybackGroup: TTSPlaybackGroup {
    let index: Int
    let done: () -> Void
    var playCount = 0
    var disposeCount = 0
    var record: ((String) -> Void)?
    var enterPlay: (() -> Void)?
    var leavePlay: (() -> Void)?
    var onPlay: (() -> Void)?
    var onDispose: (() -> Void)?

    init(index: Int, done: @escaping () -> Void) {
        self.index = index
        self.done = done
    }

    func play() {
        enterPlay?()
        defer { leavePlay?() }
        playCount += 1
        record?("play\(index)")
        onPlay?()
    }

    func dispose() {
        // mock 故意不自动忽略重复 dispose，以便测试能发现队列的重复清理问题。
        disposeCount += 1
        record?("dispose\(index)")
        onDispose?()
    }

    func complete() { done() }
}

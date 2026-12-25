import Foundation
import XCTest
@testable import EnglishLearning

/// `AppUndoToastStore` 确定性单元测试：
/// 使用手动可控时钟调度器（零 `sleep`），覆盖 3s/5s/8s(VoiceOver) 时长、圆环倒计时递减、
/// 撤销回滚、倒计时到期提交、划走提交、新 Toast 单槽顶替、退后台/登出 flush 与严格幂等互斥结算。
@MainActor
final class AppUndoToastTests: XCTestCase {
    private final class ManualToken: AppUndoToastCancellable {
        var isCancelled = false
        func cancel() { isCancelled = true }
    }

    @MainActor
    private final class ManualUndoToastScheduler: AppUndoToastScheduling {
        struct ScheduledTimer {
            let interval: TimeInterval
            let token: ManualToken
            let handler: @MainActor () -> Void
        }

        private(set) var timers: [ScheduledTimer] = []

        func scheduleRepeating(
            interval: TimeInterval,
            handler: @escaping @MainActor () -> Void
        ) -> any AppUndoToastCancellable {
            let token = ManualToken()
            timers.append(ScheduledTimer(interval: interval, token: token, handler: handler))
            return token
        }

        /// 模拟推进若干个 tick（仅驱动尚未取消的定时器）。
        func advance(ticks: Int) {
            for _ in 0..<ticks {
                for timer in timers where !timer.token.isCancelled {
                    timer.handler()
                }
            }
        }
    }

    func testInfoToastUsesThreeSecondDefaultAndAutoDismisses() {
        let scheduler = ManualUndoToastScheduler()
        var announcements: [String] = []
        var haptics: [AppHapticKind] = []
        let store = AppUndoToastStore(
            scheduler: scheduler,
            tickInterval: 0.5,
            isVoiceOverRunning: { false },
            announce: { announcements.append($0) },
            triggerHaptic: { haptics.append($0) }
        )

        store.showInfo("自动朗读已开启")
        XCTAssertEqual(store.current?.message, "自动朗读已开启")
        XCTAssertEqual(store.current?.totalDuration, 3.0)
        XCTAssertEqual(store.current?.isUndoable, false)
        XCTAssertEqual(announcements, ["自动朗读已开启"])
        XCTAssertEqual(haptics, [.soft])

        // 推进 2.5s（5 ticks）仍在展示
        scheduler.advance(ticks: 5)
        XCTAssertNotNil(store.current)

        // 再推进 0.5s 满 3.0s 自动收起
        scheduler.advance(ticks: 1)
        XCTAssertNil(store.current)
        XCTAssertTrue(scheduler.timers.allSatisfy(\.token.isCancelled))
    }

    func testUndoActionCancelsTimerRunsUndoOnceAndNeverCommits() {
        let scheduler = ManualUndoToastScheduler()
        var haptics: [AppHapticKind] = []
        let store = AppUndoToastStore(
            scheduler: scheduler,
            tickInterval: 0.5,
            isVoiceOverRunning: { false },
            announce: { _ in },
            triggerHaptic: { haptics.append($0) }
        )

        var undoCount = 0
        var commitCount = 0
        store.showUndo("已删除对话") {
            undoCount += 1
        } onCommit: {
            commitCount += 1
        }

        XCTAssertEqual(store.current?.totalDuration, 5.0)
        XCTAssertEqual(store.current?.remainingSeconds, 5)
        XCTAssertEqual(store.current?.remainingProgress ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(haptics, [.warning])

        // 推进 1.5s（3 ticks）：剩余 3.5s → 向上取整显示 4 秒
        scheduler.advance(ticks: 3)
        XCTAssertEqual(store.current?.remainingSeconds, 4)
        XCTAssertEqual(store.current?.remainingProgress ?? 0, 0.7, accuracy: 0.001)

        // 点击撤销：立刻触发 onUndo 与 success 触觉，并禁止重复撤销或提交
        store.performUndo()
        store.performUndo()
        store.flushPendingCommits()
        scheduler.advance(ticks: 20)

        XCTAssertNil(store.current)
        XCTAssertEqual(undoCount, 1)
        XCTAssertEqual(commitCount, 0)
        XCTAssertEqual(haptics, [.warning, .success])
    }

    func testTimeoutSwipeReplaceAndFlushEachCommitExactlyOnce() {
        // 1. 倒计时到期提交
        do {
            let scheduler = ManualUndoToastScheduler()
            let store = AppUndoToastStore(scheduler: scheduler, tickInterval: 1.0, isVoiceOverRunning: { false }, announce: { _ in }, triggerHaptic: { _ in })
            var undos = 0, commits = 0
            store.showUndo("已移出生词", onUndo: { undos += 1 }, onCommit: { commits += 1 })
            scheduler.advance(ticks: 5)
            store.performUndo()
            store.flushPendingCommits()
            XCTAssertNil(store.current)
            XCTAssertEqual(undos, 0)
            XCTAssertEqual(commits, 1)
        }

        // 2. 向下或向左划走立即单次提交
        do {
            let scheduler = ManualUndoToastScheduler()
            let store = AppUndoToastStore(scheduler: scheduler, tickInterval: 1.0, isVoiceOverRunning: { false }, announce: { _ in }, triggerHaptic: { _ in })
            var commits = 0
            store.showUndo("已清空离线缓存", onUndo: {}, onCommit: { commits += 1 })
            store.dismiss(commit: true)
            store.dismiss(commit: true)
            scheduler.advance(ticks: 10)
            XCTAssertEqual(commits, 1)
        }

        // 3. 单槽顶替：第二条消息到来前先结算第一条
        do {
            let scheduler = ManualUndoToastScheduler()
            let store = AppUndoToastStore(scheduler: scheduler, tickInterval: 1.0, isVoiceOverRunning: { false }, announce: { _ in }, triggerHaptic: { _ in })
            var firstCommits = 0
            var secondUndos = 0
            var secondCommits = 0
            store.showUndo("第一条删除", onUndo: {}, onCommit: { firstCommits += 1 })
            store.showUndo("第二条删除", onUndo: { secondUndos += 1 }, onCommit: { secondCommits += 1 })
            XCTAssertEqual(firstCommits, 1, "单槽被新 Toast 顶替时必须先提交旧操作")
            XCTAssertEqual(store.current?.message, "第二条删除")
            store.performUndo()
            XCTAssertEqual(secondUndos, 1)
            XCTAssertEqual(secondCommits, 0)
        }

        // 4. 退后台 / 登出 flush 立即单次结算
        do {
            let scheduler = ManualUndoToastScheduler()
            let store = AppUndoToastStore(scheduler: scheduler, tickInterval: 1.0, isVoiceOverRunning: { false }, announce: { _ in }, triggerHaptic: { _ in })
            var commits = 0
            store.showUndo("待提交操作", onUndo: {}, onCommit: { commits += 1 })
            store.flushPendingCommits()
            store.flushPendingCommits()
            XCTAssertNil(store.current)
            XCTAssertEqual(commits, 1)
        }
    }

    func testVoiceOverExtendsUndoWindowToEightSecondsAndPostsAnnouncement() {
        let scheduler = ManualUndoToastScheduler()
        var announcements: [String] = []
        let store = AppUndoToastStore(
            scheduler: scheduler,
            tickInterval: 1.0,
            isVoiceOverRunning: { true },
            announce: { announcements.append($0) },
            triggerHaptic: { _ in }
        )

        var commits = 0
        store.showUndo("已删除对话", onUndo: {}, onCommit: { commits += 1 })

        XCTAssertEqual(store.current?.totalDuration, 8.0)
        XCTAssertEqual(announcements.last, "已删除对话，可点击撤销")

        // 5 秒时仍未自动提交，VoiceOver 用户仍有额外 3 秒操作窗口
        scheduler.advance(ticks: 5)
        XCTAssertNotNil(store.current)
        XCTAssertEqual(commits, 0)

        // 满 8 秒后提交
        scheduler.advance(ticks: 3)
        XCTAssertNil(store.current)
        XCTAssertEqual(commits, 1)
    }

    func testChatListModelStagedDeletionUndoAndCommitFlow() async throws {
        var deleteCalls = 0
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "DELETE" {
                deleteCalls += 1
                return MockHTTPResponse(statusCode: 204)
            }
            return try chatJSON([chatSummaryFixture()])
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.refreshConversations()
        XCTAssertEqual(model.visibleConversations.count, 1)

        // 暂藏后立刻从可见列表隐藏，且尚未发 DELETE 网络请求
        XCTAssertNotNil(model.stageDeletion(id: chatTestConversationId))
        XCTAssertTrue(model.visibleConversations.isEmpty)
        XCTAssertEqual(deleteCalls, 0)

        // 撤销后立刻原位恢复
        model.undoStagedDeletion(id: chatTestConversationId)
        XCTAssertEqual(model.visibleConversations.map(\.id), [chatTestConversationId])
        XCTAssertEqual(deleteCalls, 0)

        // 再次暂藏并到期提交：真实发 DELETE 并写入 tombstone
        XCTAssertNotNil(model.stageDeletion(id: chatTestConversationId))
        let committed = await model.commitStagedDeletion(id: chatTestConversationId)
        XCTAssertTrue(committed)
        XCTAssertEqual(deleteCalls, 1)
        XCTAssertTrue(model.conversations.isEmpty)
        XCTAssertTrue(model.pendingDeletionIDs.isEmpty)
    }
}

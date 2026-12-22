import AVFoundation
import Foundation
import XCTest
@testable import EnglishLearning

/// 音频会话协调器与 `TTSAudioEngine` 异步释放的确定性单元测试：
/// 1. 验证 `scheduleDeactivate` 永不在主线程同步调用 `AVAudioSession.setActive(false, ...)`；
/// 2. 验证在 250ms 防抖窗口内再次 `activate(...)`（模拟课文停播立刻切入听写开播）会取消前一次停用；
/// 3. 验证连续多次 `scheduleDeactivate()` 会防抖合并为单次停用；
/// 4. 验证 `TTSAudioEngine.dispose()` 绝不在主线程同步等待 `worker` 队列，立即阻断后续事件并异步释放。
final class AudioSessionCoordinatorTests: XCTestCase {
    func testScheduleDeactivateAlwaysRunsOffMainThread() {
        let mockSession = MockAudioSessionManager()
        let deactivated = expectation(description: "后台串行队列完成音频会话停用")
        mockSession.onDeactivate = { isMainThread in
            XCTAssertFalse(isMainThread, "AVAudioSession.setActive(false) 绝不能在主线程同步执行")
            deactivated.fulfill()
        }

        let coordinator = AudioSessionCoordinator(
            session: mockSession,
            deactivateQueue: DispatchQueue(label: "test.audio.session.off-main")
        )
        try? coordinator.activate(category: .playback, mode: .spokenAudio)
        coordinator.scheduleDeactivate(delayNanoseconds: 0)

        // scheduleDeactivate 必须立即异步返回，不能在调用线程同步触发停用。
        wait(for: [deactivated], timeout: 2.0)
        XCTAssertEqual(mockSession.activateCount, 1)
        XCTAssertEqual(mockSession.deactivateCount, 1)
    }

    func testReactivationWithinDebounceWindowCancelsPendingDeactivate() throws {
        let mockSession = MockAudioSessionManager()
        let scheduler = ManualDeactivateScheduler()
        let coordinator = AudioSessionCoordinator(
            session: mockSession,
            scheduler: { delay, work in scheduler.schedule(delay, work) }
        )

        // 模拟：课文开始播放 -> 点击听写暂停课文（预约停用）-> 听写页在 250ms 窗口内激活播放。
        try coordinator.activate(category: .playback, mode: .spokenAudio)
        coordinator.scheduleDeactivate(delayNanoseconds: 250_000_000)
        XCTAssertEqual(scheduler.pendingCount, 1)
        XCTAssertEqual(mockSession.deactivateCount, 0)

        try coordinator.activate(category: .playback, mode: .spokenAudio)
        // 即使强行触发先前已预约的回调，也因已取消/代次过期而不会执行停用。
        scheduler.fireAllIncludingCancelled()

        XCTAssertEqual(mockSession.activateCount, 2)
        XCTAssertEqual(mockSession.deactivateCount, 0, "窗口内重新激活后必须跳过旧的停用请求")
    }

    func testConsecutiveDeactivateRequestsCoalesceIntoSingleSystemCall() throws {
        let mockSession = MockAudioSessionManager()
        let scheduler = ManualDeactivateScheduler()
        let coordinator = AudioSessionCoordinator(
            session: mockSession,
            scheduler: { delay, work in scheduler.schedule(delay, work) }
        )

        try coordinator.activate(category: .playback, mode: .spokenAudio)
        coordinator.scheduleDeactivate(delayNanoseconds: 250_000_000)
        coordinator.scheduleDeactivate(delayNanoseconds: 250_000_000)
        coordinator.scheduleDeactivate(delayNanoseconds: 250_000_000)

        scheduler.fireActiveOnly()
        XCTAssertEqual(mockSession.deactivateCount, 1, "连续多次暂停/释放应防抖合并为一次后台停用")
    }

    func testTTSAudioEngineDisposeNeverBlocksMainThreadWhenWorkerIsBusy() async {
        let busyWorker = DispatchQueue(label: "test.tts.engine.busy-worker")
        let workerEntered = expectation(description: "worker 已占用队列")
        let workerReleased = DispatchSemaphore(value: 0)
        let disposedOnWorker = expectation(description: "释放任务在后台 worker 队列执行完毕")

        // 先占住 worker 串行队列，模拟正在执行 AudioFileStreamParseBytes / AudioQueue 操作。
        busyWorker.async {
            workerEntered.fulfill()
            _ = workerReleased.wait(timeout: .now() + 5)
        }
        await fulfillment(of: [workerEntered], timeout: 2.0)

        let eventRecorder = LockedEvents()
        let engine = TTSAudioEngine(
            worker: busyWorker,
            onDisposeOnWorker: {
                XCTAssertFalse(Thread.isMainThread, "AudioQueue/AudioFileStream 销毁必须在后台 worker 队列完成")
                disposedOnWorker.fulfill()
            },
            event: { eventRecorder.append($0) }
        )

        // 如果这里仍采用旧版 worker.sync，调用方会在此处永久死锁直至超时。
        // 新版 dispose() 必须立刻置位并异步派发，瞬时返回。
        engine.dispose()
        XCTAssertTrue(engine.isDisposed, "dispose() 必须在返回前立即阻断后续操作与事件")

        // 释放后再次 append/finish 必须立刻抛出 CancellationError，不再排队阻塞。
        do {
            try await engine.append(Data([0x01, 0x02]))
            XCTFail("已销毁的 engine 不应继续接收音频字节")
        } catch is CancellationError {
            // 预期路径
        } catch {
            XCTFail("预期 CancellationError，实际收到：\(error)")
        }

        // 放行被阻塞的 worker 队列，验证异步释放任务随后正常在后台执行完毕且无多余事件。
        workerReleased.signal()
        await fulfillment(of: [disposedOnWorker], timeout: 2.0)
        XCTAssertTrue(eventRecorder.snapshot().isEmpty)
    }
}

/// 线程安全的事件记录盒，供 `TTSAudioEngine` 多线程事件回调测试使用。
private final class LockedEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [TTSAudioEngine.Event] = []

    func append(_ event: TTSAudioEngine.Event) {
        lock.lock()
        storage.append(event)
        lock.unlock()
    }

    func snapshot() -> [TTSAudioEngine.Event] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// 线程安全的假系统音频会话，用于记录激活/停用次数与调用线程。
private final class MockAudioSessionManager: AudioSessionManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var _activateCount = 0
    private var _deactivateCount = 0
    var onDeactivate: ((Bool) -> Void)?

    var activateCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _activateCount
    }

    var deactivateCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _deactivateCount
    }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {}

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        let isMain = Thread.isMainThread
        lock.lock()
        if active {
            _activateCount += 1
        } else {
            _deactivateCount += 1
        }
        let callback = onDeactivate
        lock.unlock()
        if !active {
            callback?(isMain)
        }
    }
}

/// 确定性可控延迟调度器：避免测试依赖任何壁钟 sleep。
private final class ManualDeactivateScheduler: @unchecked Sendable {
    private final class TaskBox: @unchecked Sendable {
        var cancelled = false
        let work: @Sendable () -> Void
        init(work: @escaping @Sendable () -> Void) { self.work = work }
    }

    private let lock = NSLock()
    private var tasks: [TaskBox] = []

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tasks.filter { !$0.cancelled }.count
    }

    func schedule(_ delayNanoseconds: UInt64, _ work: @escaping @Sendable () -> Void) -> (@Sendable () -> Void) {
        let box = TaskBox(work: work)
        lock.lock()
        tasks.append(box)
        lock.unlock()
        return { [lock] in
            lock.lock()
            box.cancelled = true
            lock.unlock()
        }
    }

    func fireActiveOnly() {
        lock.lock()
        let active = tasks.filter { !$0.cancelled }
        tasks.removeAll()
        lock.unlock()
        for task in active {
            task.work()
        }
    }

    func fireAllIncludingCancelled() {
        lock.lock()
        let all = tasks
        tasks.removeAll()
        lock.unlock()
        for task in all {
            task.work()
        }
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 主线程挂死看门狗（`MainThreadWatchdog`）的 100% 确定性单元测试：
/// 使用可控虚拟时钟与可控主线程心跳派发器（零壁钟 sleep），验证：
/// 1. 前台主线程无响应超过阈值时落盘 1 份 `Main Thread Hang` 日志，且合并导出文件包含时长与脱敏面包屑；
/// 2. 连续多次超时不重复刷写，主线程恢复心跳后重新武装；
/// 3. 退后台/失活态自动暂停且清除在途计时，不误报；
/// 4. 调试器挂载（`P_TRACED`）时不误报；
/// 5. 遵守 `CrashLogStore.maxReports` 轮转上限与敏感词脱敏规则。
final class MainThreadWatchdogTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MainThreadWatchdogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        try super.tearDownWithError()
    }

    func testForegroundHangWritesSingleReportIncludesBreadcrumbsAndRearmsAfterRecovery() throws {
        let store = CrashLogStore(directory: tempDirectory, maxReports: 10)
        store.recordBreadcrumb("lesson:open")
        store.recordBreadcrumb("lesson:audio.play")
        store.recordBreadcrumb("lesson:dictation.open")

        let clock = VirtualClock(uptime: 100.0, date: Date(timeIntervalSince1970: 1_766_400_000))
        let dispatcher = ControllablePingDispatcher()
        let watchdog = MainThreadWatchdog(
            store: store,
            intervalSeconds: 1.0,
            hangThresholdSeconds: 4.0,
            nowProvider: { clock.uptime },
            dateProvider: { clock.date },
            mainPingDispatcher: { dispatcher.dispatch($0) },
            debuggerDetector: { false },
            shouldSkipStart: { false }
        )

        watchdog.setForegroundActive(true)

        // 第 1 次 tick：发出主线程心跳（但模拟主线程卡死，暂不执行 pong）。
        XCTAssertNil(watchdog.evaluateTick())
        XCTAssertEqual(dispatcher.pendingCount, 1)

        // 经过 3.5 秒仍未到 4.0 秒阈值，不应写入日志。
        clock.advance(by: 3.5)
        XCTAssertNil(watchdog.evaluateTick())
        XCTAssertTrue(store.listReports().isEmpty)

        // 累计 4.5 秒（>= 4.0 秒）：写入 1 份 Main Thread Hang 日志。
        clock.advance(by: 1.0)
        let firstReportURL = try XCTUnwrap(watchdog.evaluateTick())
        XCTAssertEqual(store.listReports().count, 1)

        // 同一轮卡死持续到 10 秒：必须防刷屏，不得重复写入第 2 份日志。
        clock.advance(by: 5.5)
        XCTAssertNil(watchdog.evaluateTick())
        XCTAssertEqual(store.listReports().count, 1)

        // 验证合并导出文件包含挂死标题、卡死时长与脱敏路由面包屑。
        let exportURL = try XCTUnwrap(store.combinedExportURL())
        let exportedText = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertTrue(exportedText.contains("Main Thread Hang"))
        XCTAssertTrue(exportedText.contains("HangDurationSeconds: 4.50"))
        XCTAssertTrue(exportedText.contains("lesson:open"))
        XCTAssertTrue(exportedText.contains("lesson:audio.play"))
        XCTAssertTrue(exportedText.contains("lesson:dictation.open"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstReportURL.path))

        // 模拟主线程恢复响应心跳（执行 pong）-> 看门狗重新武装。
        dispatcher.respondAll()
        clock.advance(by: 1.0)
        XCTAssertNil(watchdog.evaluateTick(), "恢复后的首次 tick 重新发出新心跳")
        XCTAssertEqual(dispatcher.pendingCount, 1)

        // 再次发生超过 4.0 秒的无响应 -> 能够落盘第 2 份日志。
        clock.advance(by: 5.0)
        XCTAssertNotNil(watchdog.evaluateTick())
        XCTAssertEqual(store.listReports().count, 2)
    }

    func testBackgroundAndDebuggerStatesSuppressFalsePositiveReports() {
        let store = CrashLogStore(directory: tempDirectory, maxReports: 10)
        let clock = VirtualClock(uptime: 50.0, date: Date(timeIntervalSince1970: 1_766_401_000))
        let dispatcher = ControllablePingDispatcher()
        let debuggerAttached = LockedFlag(false)

        let watchdog = MainThreadWatchdog(
            store: store,
            intervalSeconds: 1.0,
            hangThresholdSeconds: 4.0,
            nowProvider: { clock.uptime },
            dateProvider: { clock.date },
            mainPingDispatcher: { dispatcher.dispatch($0) },
            debuggerDetector: { debuggerAttached.value },
            shouldSkipStart: { false }
        )

        // 1. 前台发出心跳后立刻退后台，即使后台挂起 60 秒也不得误报。
        watchdog.setForegroundActive(true)
        XCTAssertNil(watchdog.evaluateTick())
        watchdog.setForegroundActive(false)
        clock.advance(by: 60.0)
        XCTAssertNil(watchdog.evaluateTick())
        XCTAssertTrue(store.listReports().isEmpty, "后台或非活跃态必须暂停看门狗，不得误报")

        // 2. 回到前台但处于 Xcode 调试器断点挂起状态，也不得误报。
        watchdog.setForegroundActive(true)
        debuggerAttached.value = true
        XCTAssertNil(watchdog.evaluateTick())
        clock.advance(by: 30.0)
        XCTAssertNil(watchdog.evaluateTick())
        XCTAssertTrue(store.listReports().isEmpty, "检测到调试器（P_TRACED）时不得误报")
    }

    func testWatchdogRespectsMaxReportsRotationAndBreadcrumbRedaction() throws {
        let store = CrashLogStore(directory: tempDirectory, maxReports: 3)
        store.recordBreadcrumb("Authorization: Bearer top-secret-token")
        store.recordBreadcrumb("lesson:dictation.open")

        let clock = VirtualClock(uptime: 10.0, date: Date(timeIntervalSince1970: 1_766_402_000))
        let dispatcher = ControllablePingDispatcher()
        let watchdog = MainThreadWatchdog(
            store: store,
            intervalSeconds: 1.0,
            hangThresholdSeconds: 4.0,
            nowProvider: { clock.uptime },
            dateProvider: { clock.date },
            mainPingDispatcher: { dispatcher.dispatch($0) },
            debuggerDetector: { false },
            shouldSkipStart: { false }
        )

        watchdog.setForegroundActive(true)
        for _ in 0..<5 {
            _ = watchdog.evaluateTick()
            clock.advance(by: 5.0)
            XCTAssertNotNil(watchdog.evaluateTick())
            dispatcher.respondAll()
            clock.advance(by: 60.0)
        }

        let reports = store.listReports()
        XCTAssertEqual(reports.count, 3, "挂死日志必须遵守 CrashLogStore 的 maxReports 轮转上限")
        let exportURL = try XCTUnwrap(store.combinedExportURL())
        let exportedText = try String(contentsOf: exportURL, encoding: .utf8)
        XCTAssertFalse(exportedText.contains("top-secret-token"), "敏感凭据绝不能进入导出的挂死日志")
        XCTAssertTrue(exportedText.contains("[redacted]"))
        XCTAssertTrue(exportedText.contains("lesson:dictation.open"))
    }
}

/// 确定性虚拟时钟，供看门狗单测精确推进时间。
private final class VirtualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _uptime: TimeInterval
    private var _date: Date

    init(uptime: TimeInterval, date: Date) {
        self._uptime = uptime
        self._date = date
    }

    var uptime: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return _uptime
    }

    var date: Date {
        lock.lock()
        defer { lock.unlock() }
        return _date
    }

    func advance(by seconds: TimeInterval) {
        lock.lock()
        _uptime += seconds
        _date = _date.addingTimeInterval(seconds)
        lock.unlock()
    }
}

/// 可控主线程心跳派发器：测试可以随时决定让主线程“卡住不响应”还是“恢复响应”。
private final class ControllablePingDispatcher: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [@Sendable () -> Void] = []

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pending.count
    }

    func dispatch(_ block: @escaping @Sendable () -> Void) {
        lock.lock()
        pending.append(block)
        lock.unlock()
    }

    func respondAll() {
        lock.lock()
        let callbacks = pending
        pending.removeAll()
        lock.unlock()
        for callback in callbacks {
            callback()
        }
    }
}

/// 线程安全布尔标记，便于在 `@Sendable` 闭包里切换调试器挂载状态。
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ initialValue: Bool) {
        self.storage = initialValue
    }

    var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}

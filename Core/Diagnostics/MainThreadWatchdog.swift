import Darwin
import Foundation
import UIKit

/// 主线程挂死看门狗（零第三方依赖）：
/// - 为什么需要它：现有的 `CrashLogStore` 只能捕获 ObjC 未捕获异常和 6 个 POSIX 致命信号；
///   当主线程陷入死锁或 SwiftUI 无限更新循环（系统 Watchdog `0x8BADF00D` 发出不可捕获的 `SIGKILL`）时，
///   App 强退后不会留下崩溃日志。
/// - 核心工作方式：
///   1. 仅在 App 处于**前台活跃态**时运行；收到退后台或非活跃通知时立刻暂停，防止系统挂起进程引发误报；
///   2. 专用后台串行队列每秒向主线程投递一次极轻量的心跳回调（ping → pong）；
///   3. 若连续超过阈值（默认 4.0 秒）未收到主线程回应，直接复用 `CrashLogStore.writeReport` 落盘 1 份
///      `Main Thread Hang` 诊断日志，附带卡死时长、App/设备信息及最近 20 条脱敏路由面包屑；
///   4. 单次挂死只落盘 1 份防刷屏，直到主线程恢复响应心跳后才重新武装；
///   5. 安全取舍：绝不调用高风险的 `thread_suspend` 跨线程挂起主线程抓栈，确保 0 二次死锁风险。
final class MainThreadWatchdog: @unchecked Sendable {
    /// 应用全局共享看门狗实例，默认输出到 `CrashLogStore.shared`。
    static let shared = MainThreadWatchdog()

    /// 诊断日志存储目标（默认 `CrashLogStore.shared`，单测可注入临时目录实例）。
    private let store: CrashLogStore
    /// 后台定时检测间隔（秒），默认 1.0 秒。
    private let intervalSeconds: TimeInterval
    /// 判定主线程卡死的连续无响应阈值（秒），默认 4.0 秒。
    private let hangThresholdSeconds: TimeInterval
    /// 单调时钟读取器（默认 `ProcessInfo.processInfo.systemUptime`，单测可注入虚拟时钟）。
    private let nowProvider: @Sendable () -> TimeInterval
    /// 日志写入日期读取器（默认当前 `Date()`，单测可注入固定时间保证排序确定）。
    private let dateProvider: @Sendable () -> Date
    /// 向主线程投递心跳回调的派发器（默认 `DispatchQueue.main.async`，单测可注入手动控制开关）。
    private let mainPingDispatcher: @Sendable (@escaping @Sendable () -> Void) -> Void
    /// 检测当前是否挂接 Xcode 调试器（`P_TRACED`）；命中断点暂停主线程时不误报卡死。
    private let debuggerDetector: @Sendable () -> Bool
    /// 判断是否跳过全局启动（`#if DEBUG` 下在 XCTest 或 `--debug-seed` 截图模式自动跳过）。
    private let shouldSkipStart: @Sendable () -> Bool

    /// 后台检测专用串行队列，绝不占用主线程或高优先级音频线程。
    private let queue = DispatchQueue(label: "english-learning.watchdog.main-thread", qos: .utility)
    /// 保护全部内部可变状态的互斥锁。
    private let lock = NSLock()

    /// 看门狗是否已启动。
    private var isStarted = false
    /// 当前 App 是否处于前台活跃态（后台或失活态下为 `false`）。
    private var isForegroundActive = false
    /// 本轮已发出但尚未收到主线程回应的心跳起始单调时间；`nil` 表示主线程当前健康空闲。
    private var pendingPingSince: TimeInterval?
    /// 心跳代次编号：防止退后台或旧一轮迟到的心跳回应误清新一轮状态。
    private var pingToken: UInt64 = 0
    /// 标记当前这次挂死是否已经落盘，避免同一卡死期间每秒重复刷写日志。
    private var hasReportedCurrentHang = false

    /// 后台定时器引用。
    private var timer: DispatchSourceTimer?
    /// App 前后台切换通知观察者集合。
    private var lifecycleObservers: [NSObjectProtocol] = []

    /// 构造主线程看门狗。所有外部依赖均提供合理默认值，生产直接用 `MainThreadWatchdog.shared`，
    /// 单元测试则可通过参数注入虚拟时钟与可控心跳派发器实现 100% 确定性验证。
    init(
        store: CrashLogStore = .shared,
        intervalSeconds: TimeInterval = 1.0,
        hangThresholdSeconds: TimeInterval = 4.0,
        nowProvider: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        dateProvider: @escaping @Sendable () -> Date = { Date() },
        mainPingDispatcher: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void = { block in
            DispatchQueue.main.async(execute: block)
        },
        debuggerDetector: @escaping @Sendable () -> Bool = { MainThreadWatchdog.isDebuggerAttached() },
        shouldSkipStart: @escaping @Sendable () -> Bool = { MainThreadWatchdog.defaultShouldSkipStart() }
    ) {
        self.store = store
        self.intervalSeconds = max(0.1, intervalSeconds)
        self.hangThresholdSeconds = max(0.5, hangThresholdSeconds)
        self.nowProvider = nowProvider
        self.dateProvider = dateProvider
        self.mainPingDispatcher = mainPingDispatcher
        self.debuggerDetector = debuggerDetector
        self.shouldSkipStart = shouldSkipStart
    }

    /// 启动全局主线程挂死看门狗（幂等，仅启动一次）。
    func start() {
        if shouldSkipStart() {
            return
        }

        lock.lock()
        guard !isStarted else {
            lock.unlock()
            return
        }
        isStarted = true
        // 启动阶段先假设即将进入前台，随后通过主线程异步校对 `UIApplication.shared.applicationState` 与生命周期通知。
        isForegroundActive = true
        lock.unlock()

        installLifecycleObservers()
        // `UIApplication.shared` 属于 MainActor 隔离，使用 MainActor Task 异步校对启动时的实际前后台状态。
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.setForegroundActive(UIApplication.shared.applicationState == .active)
        }

        let source = DispatchSource.makeTimerSource(queue: queue)
        let intervalMs = max(100, Int((intervalSeconds * 1_000).rounded()))
        source.schedule(
            deadline: .now() + .milliseconds(intervalMs),
            repeating: .milliseconds(intervalMs),
            leeway: .milliseconds(100)
        )
        source.setEventHandler { [weak self] in
            self?.evaluateTick()
        }

        lock.lock()
        // 若在准备定时器期间已被外部 stop()，则直接取消而不挂起。
        if isStarted {
            timer = source
            lock.unlock()
            source.resume()
        } else {
            lock.unlock()
            source.cancel()
        }
    }

    /// 停止看门狗并释放定时器与前后台通知观察者。
    func stop() {
        lock.lock()
        isStarted = false
        isForegroundActive = false
        pendingPingSince = nil
        hasReportedCurrentHang = false
        pingToken &+= 1
        let activeTimer = timer
        timer = nil
        let observers = lifecycleObservers
        lifecycleObservers = []
        lock.unlock()

        activeTimer?.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// 更新前后台活跃状态：
    /// - 离开前台（`false`）时立即暂停心跳检测并清空未完成计时，绝不把系统后台挂起误判为卡死；
    /// - 回到前台（`true`）时重置状态，从下一次 tick 起重新监测。
    func setForegroundActive(_ active: Bool) {
        lock.lock()
        isForegroundActive = active
        pendingPingSince = nil
        hasReportedCurrentHang = false
        pingToken &+= 1
        lock.unlock()
    }

    /// 执行一次看门狗检测步进（生产由后台 `DispatchSourceTimer` 周期调用，单元测试可直接同步调用）：
    /// - 若非前台活跃态或检测到调试器挂载，直接清空待响应状态并返回；
    /// - 若尚无在途心跳，则发出一次新心跳并记录起始时间；
    /// - 若已有在途心跳且累计耗时达到 `hangThresholdSeconds`，则写入唯一一份 `Main Thread Hang` 报告。
    @discardableResult
    func evaluateTick() -> URL? {
        if debuggerDetector() {
            lock.lock()
            pendingPingSince = nil
            hasReportedCurrentHang = false
            pingToken &+= 1
            lock.unlock()
            return nil
        }

        let now = nowProvider()
        var tokenToPing: UInt64?
        var hangDurationToReport: TimeInterval?

        lock.lock()
        guard isForegroundActive else {
            lock.unlock()
            return nil
        }

        if let since = pendingPingSince {
            let elapsed = max(0, now - since)
            if elapsed >= hangThresholdSeconds, !hasReportedCurrentHang {
                hasReportedCurrentHang = true
                hangDurationToReport = elapsed
            }
        } else {
            pingToken &+= 1
            pendingPingSince = now
            tokenToPing = pingToken
        }
        lock.unlock()

        if let token = tokenToPing {
            mainPingDispatcher { [weak self] in
                self?.recordMainThreadPong(token: token)
            }
        }

        if let duration = hangDurationToReport {
            let durationText = String(format: "%.2f", duration)
            let thresholdText = String(format: "%.2f", hangThresholdSeconds)
            let body = """
            Event: Main thread unresponsive while app is foreground active
            HangDurationSeconds: \(durationText)
            ThresholdSeconds: \(thresholdText)
            StackCapture: skipped (safe watchdog mode without thread_suspend)
            """
            return store.writeReport(title: "Main Thread Hang", body: body, date: dateProvider())
        }

        return nil
    }

    /// 主线程响应心跳（pong）：清空当前计时并重新武装看门狗，使后续新的卡死能再次被记录。
    private func recordMainThreadPong(token: UInt64) {
        lock.lock()
        if token == pingToken {
            pendingPingSince = nil
            hasReportedCurrentHang = false
        }
        lock.unlock()
    }

    /// 监听 App 前台活跃/失活/退后台通知，严格限定看门狗只在前台活跃态工作。
    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        let becameActive = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.setForegroundActive(true)
        }
        let willResignActive = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.setForegroundActive(false)
        }
        let didEnterBackground = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.setForegroundActive(false)
        }

        lock.lock()
        lifecycleObservers = [becameActive, willResignActive, didEnterBackground]
        lock.unlock()
    }

    /// 通过 Darwin `sysctl` 查询当前进程是否带有 `P_TRACED` 标志（即正被 Xcode/LLDB 调试）。
    /// 当开发者打断点挂起主线程时，看门狗必须自动退让，避免产生误报日志。
    static func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var size = MemoryLayout<kinfo_proc>.stride
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard result == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

    /// 默认判断是否跳过自动启动：在 `#if DEBUG` 下复用 `CrashLogStore` 的测试/截图隔离条件。
    private static func defaultShouldSkipStart() -> Bool {
        #if DEBUG
        return CrashLogStore.shouldSkipGlobalInstallInDebug()
        #else
        return false
        #endif
    }

    deinit {
        stop()
    }
}

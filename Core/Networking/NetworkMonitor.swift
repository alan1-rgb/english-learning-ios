import Foundation
import Network

/// 网络可达性提供协议：
/// 抽象出只读在线状态与变更回调，生产环境使用系统 `NWPathMonitor`，
/// 单元测试可注入 `ManualNetworkMonitor` 实现 100% 确定性的离线/重连模拟，不依赖真实网络。
protocol NetworkReachabilityProviding: AnyObject, Sendable {
    /// 当前网络路径是否满足连接条件（`true` 表示在线，`false` 表示离线）。
    var isOnline: Bool { get }

    /// 启动网络状态监听；仅当在线状态真实发生变化时回调 `onChange`。
    func start(onChange: @escaping @Sendable (Bool) -> Void)

    /// 停止网络状态监听并释放底层回调，避免对象释放后继续触发通知。
    func stop()
}

/// 生产环境网络可达性监听器：基于 Apple 官方 `Network.NWPathMonitor`。
/// 所有系统路径回调都在独立后台串行队列执行，并通过 `NSLock` 保证多线程读写安全与状态去重。
final class SystemNetworkMonitor: NetworkReachabilityProviding, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.englishlearning.network-monitor", qos: .utility)
    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private var onChangeHandler: (@Sendable (Bool) -> Void)?
    /// 初始默认认为在线，避免冷启动尚未收到首个系统路径回调前误判离线而误阻断首次联网请求。
    private var currentOnline = true

    var isOnline: Bool {
        lock.lock()
        let value = currentOnline
        lock.unlock()
        return value
    }

    func start(onChange: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        // 若此前已启动过，先取消旧 monitor，确保单实例不会产生重复回调。
        let oldMonitor = monitor
        onChangeHandler = onChange
        let newMonitor = NWPathMonitor()
        monitor = newMonitor
        lock.unlock()

        oldMonitor?.cancel()

        newMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = (path.status == .satisfied)
            let callback = self.updateOnlineStateIfChanged(satisfied)
            callback?(satisfied)
        }
        newMonitor.start(queue: queue)
    }

    func stop() {
        lock.lock()
        let activeMonitor = monitor
        monitor = nil
        onChangeHandler = nil
        lock.unlock()

        activeMonitor?.cancel()
    }

    /// 原子更新在线状态；仅当值确实发生变化时返回回调闭包，防止系统高频抖动触发无意义重放。
    private func updateOnlineStateIfChanged(_ newValue: Bool) -> (@Sendable (Bool) -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        guard currentOnline != newValue else { return nil }
        currentOnline = newValue
        return onChangeHandler
    }

    deinit {
        stop()
    }
}

/// 手动可控的网络可达性替身：供单元测试和离线预览确定性切换在线/离线状态。
final class ManualNetworkMonitor: NetworkReachabilityProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var currentOnline: Bool
    private var onChangeHandler: (@Sendable (Bool) -> Void)?

    init(isOnline: Bool = true) {
        self.currentOnline = isOnline
    }

    var isOnline: Bool {
        lock.lock()
        let value = currentOnline
        lock.unlock()
        return value
    }

    func start(onChange: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        onChangeHandler = onChange
        lock.unlock()
    }

    func stop() {
        lock.lock()
        onChangeHandler = nil
        lock.unlock()
    }

    /// 切换在线状态；仅当状态发生真实变化时通知监听者（与 `SystemNetworkMonitor` 行为完全一致）。
    func setOnline(_ online: Bool) {
        lock.lock()
        let changed = (currentOnline != online)
        currentOnline = online
        let handler = changed ? onChangeHandler : nil
        lock.unlock()
        handler?(online)
    }
}

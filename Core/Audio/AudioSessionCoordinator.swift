import AVFoundation
import Foundation

/// 抽象系统 `AVAudioSession` 的最小操作协议：
/// 生产环境直接操作 `AVAudioSession.sharedInstance()`，单元测试则可注入假实现，
/// 在不依赖真机硬件或 `mediaserverd` 进程的情况下验证线程调度与防抖取消逻辑。
protocol AudioSessionManaging: AnyObject, Sendable {
    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws
    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
}

/// 默认的系统音频会话实现，直接转发给 `AVAudioSession.sharedInstance()`。
final class SystemAudioSessionManager: AudioSessionManaging, @unchecked Sendable {
    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {
        try AVAudioSession.sharedInstance().setCategory(category, mode: mode, options: options)
    }

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        try AVAudioSession.sharedInstance().setActive(active, options: options)
    }
}

/// 音频会话协调器（零第三方依赖）：
/// - 解决的核心问题：在主线程同步调用 `AVAudioSession.setActive(false, options: .notifyOthersOnDeactivation)`
///   是一次跨进程 XPC 调用（与系统 `mediaserverd` 交互），真机播放或蓝牙耳机场景下可能阻塞主线程数秒，
///   甚至在课文停播立刻切入听写开播时引发会话争夺；
/// - 工作原理：
///   1. 每次 `activate(...)` 会递增激活代次 `generation`，并立即取消任何尚未执行的延迟停用任务；
///   2. 每次 `scheduleDeactivate(...)` 不阻塞主线程，而是把停用动作派发到专用后台串行队列，
///      默认延迟 250ms 后先核对代次是否仍未变化，确认无新音频接管后再调用系统停用接口；
///   3. 如果 250ms 内同一 App 的听写页或另一个播放器立刻重新 `activate(...)`，旧的停用任务会自动跳过，
///      既不会卡住主线程，也不会误把其他音乐 App 唤醒或打断新播音频。
final class AudioSessionCoordinator: @unchecked Sendable {
    /// 全 App 共用的默认协调器实例。
    static let shared = AudioSessionCoordinator()

    /// 延迟调度闭包签名：接收延迟纳秒数与待执行闭包，返回一个用于取消本次调度的无参闭包。
    typealias DeactivateScheduler = @Sendable (UInt64, @escaping @Sendable () -> Void) -> (@Sendable () -> Void)

    /// 保护 `generation` 与 `cancelPendingDeactivate` 的互斥锁，保证主线程、后台队列与 `deinit` 并发访问安全。
    private let lock = NSLock()
    /// 底层系统音频会话操作对象（生产为 `AVAudioSession.sharedInstance()`，测试为 mock）。
    private let session: any AudioSessionManaging
    /// 负责将停用任务异步投递到后台的调度器（生产为专用串行后台队列，测试可注入可控调度器）。
    private let scheduler: DeactivateScheduler
    /// 激活代次计数器：每次调用 `activate` 递增 1，用于让旧的延迟停用任务自动失效。
    private var generation: UInt64 = 0
    /// 保存当前尚未执行的延迟停用任务的取消句柄，便于新激活或新停用请求到来时及时取消。
    private var cancelPendingDeactivate: (@Sendable () -> Void)?
    /// 与 `cancelPendingDeactivate` 配对的唯一令牌，用于在任务完成时精准清理自身，不误伤新调度。
    private var pendingDeactivateToken: UUID?

    /// 构造音频会话协调器。
    /// - Parameters:
    ///   - session: 底层音频会话实现，默认使用系统 `AVAudioSession`。
    ///   - deactivateQueue: 默认生产环境使用的专用后台串行队列（按顺序执行停用，永不占用主线程）。
    ///   - scheduler: 可选自定义延迟调度器；测试中注入可控调度器即可实现无 `sleep` 的确定性单测。
    init(
        session: any AudioSessionManaging = SystemAudioSessionManager(),
        deactivateQueue: DispatchQueue = DispatchQueue(label: "english-learning.audio.session", qos: .utility),
        scheduler: DeactivateScheduler? = nil
    ) {
        self.session = session
        if let scheduler {
            self.scheduler = scheduler
        } else {
            // 默认调度器：把停用任务包装成 DispatchWorkItem 投递到专用后台串行队列执行。
            self.scheduler = { delayNanoseconds, work in
                let item = DispatchWorkItem(block: work)
                if delayNanoseconds == 0 {
                    deactivateQueue.async(execute: item)
                } else {
                    let clamped = Int(min(delayNanoseconds, UInt64(Int.max)))
                    deactivateQueue.asyncAfter(deadline: .now() + .nanoseconds(clamped), execute: item)
                }
                return { item.cancel() }
            }
        }
    }

    /// 激活系统音频会话，并取消所有待执行的延迟停用任务。
    /// - Parameters:
    ///   - category: 音频会话类别（例如 `.playback` 或 `.playAndRecord`）。
    ///   - mode: 音频会话模式（例如 `.spokenAudio` 或 `.default`）。
    ///   - options: 附加选项（默认空集合，录音或混音场景可按需传入）。
    func activate(
        category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions = []
    ) throws {
        // 先递增代次并取出旧取消句柄，确保锁外取消后再激活系统会话，避免锁内发生重入。
        lock.lock()
        generation &+= 1
        let previousCancel = cancelPendingDeactivate
        cancelPendingDeactivate = nil
        pendingDeactivateToken = nil
        lock.unlock()

        previousCancel?()

        try session.setCategory(category, mode: mode, options: options)
        try session.setActive(true, options: [])
    }

    /// 在后台串行队列延迟停用音频会话（默认延迟 250ms，带防抖合并与代次校验）。
    /// 此方法始终立即返回，绝不在调用线程（尤其是主线程）同步调用 `AVAudioSession.setActive(false, ...)`。
    /// - Parameter delayNanoseconds: 延迟纳秒数，默认 250_000_000（250 毫秒）。
    func scheduleDeactivate(delayNanoseconds: UInt64 = 250_000_000) {
        let token = UUID()
        lock.lock()
        let expectedGeneration = generation
        let previousCancel = cancelPendingDeactivate
        cancelPendingDeactivate = nil
        pendingDeactivateToken = token
        lock.unlock()

        // 连续多次暂停/释放时取消前一次待执行的停用任务，只保留最后一次防抖窗口。
        previousCancel?()

        let cancel = scheduler(delayNanoseconds) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldDeactivate = (self.generation == expectedGeneration) && (self.pendingDeactivateToken == token)
            if self.pendingDeactivateToken == token {
                self.cancelPendingDeactivate = nil
                self.pendingDeactivateToken = nil
            }
            self.lock.unlock()

            // 若等待期间已有新的播放器/录音器调用了 activate(...)，代次已前进，此处直接跳过停用。
            guard shouldDeactivate else { return }
            try? self.session.setActive(false, options: .notifyOthersOnDeactivation)
        }

        lock.lock()
        // 再次核对代次与令牌：若调度注册期间已有新的 activate(...) 或更晚的停用请求，立即取消刚刚排队的停用。
        if generation == expectedGeneration && pendingDeactivateToken == token {
            cancelPendingDeactivate = cancel
            lock.unlock()
        } else {
            lock.unlock()
            cancel()
        }
    }
}

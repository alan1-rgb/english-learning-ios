import Foundation
import UIKit

/// 方案 B 第 4.2 节：11 级语义触觉反馈底层抽象与引擎封装。
///
/// 设计要点（面向阅读代码的新手说明）：
/// 1. 全部基于 iOS 16.0+ 公开 UIKit 触觉 API（`UISelectionFeedbackGenerator` /
///    `UIImpactFeedbackGenerator` / `UINotificationFeedbackGenerator`），不碰任何私有 API；
/// 2. 支持 `prepare()` 主动预热：在用户刚按下手指准备长按或拖拽时提前唤醒 Taptic Engine，
///    能明显消除第一次震动的微小延迟；
/// 3. 支持 1.0 秒延迟释放（Delayed Deallocation）：当生成器被重置或引擎实例释放时，
///    延迟 1.0 秒再解除对底层 UIKit 生成器的强引用，避免刚触发震动对象就被销毁导致震动被系统截断；
/// 4. 内置 50ms 同类高频边沿节流：防止手指在阈值边界快速来回抖动时连续触发过多震动；
/// 5. 通过 `HapticFeedbackProviding` 协议与可注入时钟/调度器，让 XCTest 无需真机马达也能确定性验证全部逻辑。

/// 触觉冲击风格枚举（与 `UIImpactFeedbackGenerator.FeedbackStyle` 一一对应，且纯值可测试）。
enum AppHapticImpactStyle: String, Equatable, Hashable, CaseIterable, Sendable {
    case light
    case soft
    case medium
    case rigid
    case heavy

    /// 映射到 UIKit 原生枚举值。
    var uiKitStyle: UIImpactFeedbackGenerator.FeedbackStyle {
        switch self {
        case .light: return .light
        case .soft: return .soft
        case .medium: return .medium
        case .rigid: return .rigid
        case .heavy: return .heavy
        }
    }
}

/// 系统通知型触觉类型枚举（与 `UINotificationFeedbackGenerator.FeedbackType` 一一对应）。
enum AppHapticNotificationType: String, Equatable, Hashable, CaseIterable, Sendable {
    case success
    case warning
    case error

    /// 映射到 UIKit 原生枚举值。
    var uiKitType: UINotificationFeedbackGenerator.FeedbackType {
        switch self {
        case .success: return .success
        case .warning: return .warning
        case .error: return .error
        }
    }
}

/// 11 级业务语义触觉事件（精确覆盖合并版规范第 4.2 节表格）：
/// - `.tap`：轻选切换（分段控件、筛选器、句子点按、手势越区）；
/// - `.veryLight`（别名 `.click05`）：强度 `0.3` 的微弱冲击（课文长按查词、滑块微吸附）；
/// - `.click06`：强度 `0.4` 的克制轻敲（折叠/展开区确认）；
/// - `.light`：标准轻冲击（Tab 切换、闪卡翻面、收藏、停录、松开发送）；
/// - `.soft`：柔和回弹冲击（卡片归位、轻提示出现）；
/// - `.medium`：中等明确冲击（长按正式开录、上滑锁定免提录音、闪卡划过切词阈值）；
/// - `.rigid(intensity:)`：硬朗边界冲击（左滑进入取消区默认 `0.8`、120 秒上限截断 `1.0`）；
/// - `.heavy`：强提示冲击（不可逆破坏性确认、关键边界碰撞）；
/// - `.success` / `.warning` / `.error`：系统语义通知触觉（答对/撤销成功、短按放弃/Undo 弹出、答错/权限拒绝）。
enum AppHapticKind: Equatable, Hashable, Sendable {
    case tap
    case veryLight
    case click06
    case light
    case soft
    case medium
    case rigid(intensity: CGFloat = 1.0)
    case heavy
    case success
    case warning
    case error

    /// 合并版第 4.2 节中 `.veryLight` 的对应别名，强度同为 `0.3`。
    static let click05: AppHapticKind = .veryLight

    /// 规范规定的各档默认强度（规范化到 `0.0...1.0`）。
    static let veryLightIntensity: CGFloat = 0.3
    static let click06Intensity: CGFloat = 0.4
    static let cancelZoneRigidIntensity: CGFloat = 0.8

    /// 用于 50ms 边沿节流的去重键：同一语义级别短时间连发会被节流，不同级别互不阻塞。
    var throttleKey: String {
        switch self {
        case .tap: return "tap"
        case .veryLight: return "veryLight"
        case .click06: return "click06"
        case .light: return "light"
        case .soft: return "soft"
        case .medium: return "medium"
        case .rigid: return "rigid"
        case .heavy: return "heavy"
        case .success: return "success"
        case .warning: return "warning"
        case .error: return "error"
        }
    }
}

/// 底层触觉提供者协议：生产环境由 `SystemHapticFeedbackProvider` 调用 UIKit，
/// 单元测试可注入 Mock 记录所有预热、触发与 1.0s 延迟释放行为。
@MainActor
protocol HapticFeedbackProviding: AnyObject {
    func prepareSelection()
    func prepareImpact(_ style: AppHapticImpactStyle)
    func prepareNotification()
    func triggerSelection()
    func triggerImpact(_ style: AppHapticImpactStyle, intensity: CGFloat)
    func triggerNotification(_ type: AppHapticNotificationType)
    /// 回收当前缓存的底层生成器：实现方必须通过延迟释放机制保留至少 `1.0s`，防止截断正在播放的触觉。
    func scheduleRecycleGenerators()
}

/// 延迟释放调度器签名：第一个参数是延迟秒数（固定 `1.0s`），第二个参数是到期后在主线程执行的释放闭包。
typealias AppHapticDelayScheduler = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

/// 默认系统触觉提供者：按需惰性创建 UIKit FeedbackGenerator，并在回收或销毁时执行 1.0s 延迟释放。
@MainActor
final class SystemHapticFeedbackProvider: HapticFeedbackProviding {
    /// 合并版第 4.2 节规定的延迟释放时长（1.0 秒），保证最后一次脉冲完整播完。
    static let delayedDeallocationInterval: TimeInterval = 1.0

    private var selectionGenerator: UISelectionFeedbackGenerator?
    private var impactGenerators: [AppHapticImpactStyle: UIImpactFeedbackGenerator] = [:]
    private var notificationGenerator: UINotificationFeedbackGenerator?
    private let delayScheduler: AppHapticDelayScheduler
    private let releaseDelay: TimeInterval

    init(
        releaseDelay: TimeInterval = SystemHapticFeedbackProvider.delayedDeallocationInterval,
        delayScheduler: @escaping AppHapticDelayScheduler = SystemHapticFeedbackProvider.defaultDelayScheduler
    ) {
        self.releaseDelay = releaseDelay
        self.delayScheduler = delayScheduler
    }

    /// 默认基于主线程 `DispatchQueue.main.asyncAfter` 的延迟释放调度器。
    static let defaultDelayScheduler: AppHapticDelayScheduler = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            Task { @MainActor in
                work()
            }
        }
    }

    func prepareSelection() {
        let generator = obtainSelectionGenerator()
        generator.prepare()
    }

    func prepareImpact(_ style: AppHapticImpactStyle) {
        let generator = obtainImpactGenerator(style)
        generator.prepare()
    }

    func prepareNotification() {
        let generator = obtainNotificationGenerator()
        generator.prepare()
    }

    func triggerSelection() {
        let generator = obtainSelectionGenerator()
        generator.selectionChanged()
        // 触发后顺手预热下一次，并在回收前维持引用。
        generator.prepare()
    }

    func triggerImpact(_ style: AppHapticImpactStyle, intensity: CGFloat) {
        let generator = obtainImpactGenerator(style)
        let clamped = min(max(intensity, 0.0), 1.0)
        generator.impactOccurred(intensity: clamped)
        generator.prepare()
    }

    func triggerNotification(_ type: AppHapticNotificationType) {
        let generator = obtainNotificationGenerator()
        generator.notificationOccurred(type.uiKitType)
        generator.prepare()
    }

    func scheduleRecycleGenerators() {
        // 把当前所有生成器装进局部数组，清空本实例属性后，交给调度器在 1.0s 后再释放数组引用，
        // 这样即便外部不再持有它们，系统 Taptic Engine 仍有充裕时间完成最后一帧触觉输出。
        var retained: [AnyObject] = []
        if let selectionGenerator {
            retained.append(selectionGenerator)
            self.selectionGenerator = nil
        }
        if !impactGenerators.isEmpty {
            // Swift 的 `Array.append(contentsOf:)` 要求元素类型严格相等，不能把
            // `[UIImpactFeedbackGenerator]` 序列直接批量追加到 `[AnyObject]`；
            // 逐个 `append` 时单个类实例会自动向上转为 `AnyObject`，且不产生额外临时数组。
            for generator in impactGenerators.values {
                retained.append(generator)
            }
            impactGenerators.removeAll()
        }
        if let notificationGenerator {
            retained.append(notificationGenerator)
            self.notificationGenerator = nil
        }
        guard !retained.isEmpty else { return }
        delayScheduler(releaseDelay) {
            // 闭包在 1.0s 后执行完毕，局部变量 `retained` 随之安全释放。
            _ = retained.count
        }
    }

    private func obtainSelectionGenerator() -> UISelectionFeedbackGenerator {
        if let existing = selectionGenerator { return existing }
        let created = UISelectionFeedbackGenerator()
        selectionGenerator = created
        return created
    }

    private func obtainImpactGenerator(_ style: AppHapticImpactStyle) -> UIImpactFeedbackGenerator {
        if let existing = impactGenerators[style] { return existing }
        let created = UIImpactFeedbackGenerator(style: style.uiKitStyle)
        impactGenerators[style] = created
        return created
    }

    private func obtainNotificationGenerator() -> UINotificationFeedbackGenerator {
        if let existing = notificationGenerator { return existing }
        let created = UINotificationFeedbackGenerator()
        notificationGenerator = created
        return created
    }

    deinit {
        // 对象销毁时同样用 `DispatchQueue.main.asyncAfter` 将底层生成器多保活 1.0 秒再释放，
        // 避免最后一次刚触发的震动被 deinit 立即截断。
        var retained: [AnyObject] = []
        if let selectionGenerator { retained.append(selectionGenerator) }
        // 同上：逐个追加以把 `UIImpactFeedbackGenerator` 安全转为 `AnyObject`，避免 `append(contentsOf:)` 类型不匹配。
        for generator in impactGenerators.values {
            retained.append(generator)
        }
        if let notificationGenerator { retained.append(notificationGenerator) }
        guard !retained.isEmpty else { return }
        let delay = releaseDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            _ = retained.count
        }
    }
}

/// 触觉反馈总控引擎：负责 11 级事件路由、50ms 高频边沿节流与主动延迟回收调度。
@MainActor
final class AppHapticsEngine {
    /// 同类事件高频连发节流窗口（50ms），避免滑过阈值边界抖动造成连续密集震动。
    static let defaultThrottleInterval: TimeInterval = 0.05
    /// 延迟释放窗口（1.0s），对齐合并版规范第 4.2 节。
    static let defaultDelayedReleaseInterval: TimeInterval = 1.0

    private let provider: any HapticFeedbackProviding
    private let now: () -> TimeInterval
    private let throttleInterval: TimeInterval
    private let releaseDelay: TimeInterval
    private let delayScheduler: AppHapticDelayScheduler
    /// 记录每类事件最近一次真正触发的时间戳，用于 50ms 边沿去重。
    private var lastTriggeredAt: [String: TimeInterval] = [:]
    /// 代次令牌：连续触发时自动推迟延迟回收，只保留最后一次静止 1.0s 后的回收动作。
    private var recycleGeneration: UInt64 = 0

    init(
        provider: (any HapticFeedbackProviding)? = nil,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        throttleInterval: TimeInterval = AppHapticsEngine.defaultThrottleInterval,
        releaseDelay: TimeInterval = AppHapticsEngine.defaultDelayedReleaseInterval,
        delayScheduler: @escaping AppHapticDelayScheduler = SystemHapticFeedbackProvider.defaultDelayScheduler
    ) {
        self.provider = provider ?? SystemHapticFeedbackProvider(
            releaseDelay: releaseDelay,
            delayScheduler: delayScheduler
        )
        self.now = now
        self.throttleInterval = max(0, throttleInterval)
        self.releaseDelay = max(0, releaseDelay)
        self.delayScheduler = delayScheduler
    }

    /// 预热选择型触觉引擎。
    func prepareTap() {
        provider.prepareSelection()
    }

    /// 预热指定力度的冲击型触觉引擎（常用于按住说话 `touchesBegan`、长按查词与卡片起手拖拽）。
    func prepareImpact(_ style: AppHapticImpactStyle) {
        provider.prepareImpact(style)
    }

    /// 预热系统通知型触觉引擎（成功/警告/错误）。
    func prepareNotification() {
        provider.prepareNotification()
    }

    /// 触发指定语义级别的触觉反馈；返回 `true` 表示本次实际发出，`false` 表示被 50ms 节流跳过。
    @discardableResult
    func trigger(_ kind: AppHapticKind) -> Bool {
        let timestamp = now()
        let key = kind.throttleKey
        if let previous = lastTriggeredAt[key], (timestamp - previous) < throttleInterval {
            return false
        }
        lastTriggeredAt[key] = timestamp

        switch kind {
        case .tap:
            provider.triggerSelection()
        case .veryLight:
            provider.triggerImpact(.light, intensity: AppHapticKind.veryLightIntensity)
        case .click06:
            provider.triggerImpact(.light, intensity: AppHapticKind.click06Intensity)
        case .light:
            provider.triggerImpact(.light, intensity: 1.0)
        case .soft:
            provider.triggerImpact(.soft, intensity: 1.0)
        case .medium:
            provider.triggerImpact(.medium, intensity: 1.0)
        case .rigid(let intensity):
            let clamped = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 1.0
            provider.triggerImpact(.rigid, intensity: clamped)
        case .heavy:
            provider.triggerImpact(.heavy, intensity: 1.0)
        case .success:
            provider.triggerNotification(.success)
        case .warning:
            provider.triggerNotification(.warning)
        case .error:
            provider.triggerNotification(.error)
        }

        scheduleDelayedRecycle()
        return true
    }

    /// 手动安排延迟回收（例如页面退出或结束一次长按手势会话后调用）。
    func scheduleDelayedRecycle() {
        recycleGeneration &+= 1
        let expectedGeneration = recycleGeneration
        delayScheduler(releaseDelay) { [weak self] in
            guard let self, self.recycleGeneration == expectedGeneration else { return }
            self.provider.scheduleRecycleGenerators()
        }
    }

    /// 重置节流记录（仅供单元测试或状态清理使用）。
    func resetThrottleState() {
        lastTriggeredAt.removeAll()
    }
}

/// 全站统一触觉入口命名空间：业务代码只需一行 `AppHaptics.medium()` 或 `AppHaptics.prepareImpact(.medium)` 即可调用。
@MainActor
enum AppHaptics {
    /// 共享触觉引擎实例（支持在单元测试中临时替换再恢复，隔离验证业务触发链路）。
    static var shared = AppHapticsEngine()

    static func prepareTap() { shared.prepareTap() }
    static func prepareImpact(_ style: AppHapticImpactStyle) { shared.prepareImpact(style) }
    static func prepareNotification() { shared.prepareNotification() }

    @discardableResult
    static func trigger(_ kind: AppHapticKind) -> Bool { shared.trigger(kind) }

    static func tap() { shared.trigger(.tap) }
    static func veryLight() { shared.trigger(.veryLight) }
    static func click05() { shared.trigger(.click05) }
    static func click06() { shared.trigger(.click06) }
    static func light() { shared.trigger(.light) }
    static func soft() { shared.trigger(.soft) }
    static func medium() { shared.trigger(.medium) }
    static func rigid(intensity: CGFloat = 1.0) { shared.trigger(.rigid(intensity: intensity)) }
    static func heavy() { shared.trigger(.heavy) }
    static func success() { shared.trigger(.success) }
    static func warning() { shared.trigger(.warning) }
    static func error() { shared.trigger(.error) }
}

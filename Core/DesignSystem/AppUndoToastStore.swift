import Combine
import Foundation
import SwiftUI
import UIKit

/// 可取消的定时句柄协议：生产环境包装 `Timer`，单元测试可替换为手动时钟句柄实现零 `sleep` 确定性测试。
/// 故意不标注 `@MainActor`，确保在 `AppUndoToastStore.deinit`（`nonisolated`）中也能安全释放定时器而不触发并发隔离错误。
protocol AppUndoToastCancellable: AnyObject {
    func cancel()
}

/// 定时器调度器协议：用于把 `AppUndoToastStore` 的倒计时节奏与真实系统时间解耦。
@MainActor
protocol AppUndoToastScheduling: AnyObject {
    func scheduleRepeating(
        interval: TimeInterval,
        handler: @escaping @MainActor () -> Void
    ) -> any AppUndoToastCancellable
}

/// 生产环境默认调度器：在主线程 `RunLoop.common` 模式下以 20Hz（50ms）驱动倒计时进度圈，
/// 确保滚动列表时进度圈与秒数倒计时依然平滑不卡顿。
@MainActor
final class SystemUndoToastScheduler: AppUndoToastScheduling {
    private final class TimerToken: AppUndoToastCancellable {
        private var timer: Timer?

        init(timer: Timer) {
            self.timer = timer
        }

        func cancel() {
            timer?.invalidate()
            timer = nil
        }

        deinit {
            timer?.invalidate()
        }
    }

    func scheduleRepeating(
        interval: TimeInterval,
        handler: @escaping @MainActor () -> Void
    ) -> any AppUndoToastCancellable {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            Task { @MainActor in
                handler()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return TimerToken(timer: timer)
    }
}

/// 展示给 `AppUndoToastView` 的不可变视图状态快照。
struct AppUndoToastState: Equatable, Identifiable {
    /// 提示样式：普通信息提示（默认 3.0s）或可撤销破坏操作提示（默认 5.0s）。
    enum Kind: Equatable {
        case info
        case error
        case undo(actionTitle: String)
    }

    let id: UUID
    let message: String
    let kind: Kind
    /// 本条 Toast 的总展示时长（秒）。
    let totalDuration: TimeInterval
    /// 已经流逝的时长（秒，范围为 `0...totalDuration`）。
    let elapsed: TimeInterval

    /// 是否带有可点击的「撤销」按钮。
    var isUndoable: Bool {
        if case .undo = kind { return true }
        return false
    }

    /// 撤销按钮文案（非撤销样式时为 `nil`）。
    var actionTitle: String? {
        if case .undo(let title) = kind { return title }
        return nil
    }

    /// 剩余倒计时进度（`1.0` 满圈 → `0.0` 归零），用于驱动 `24×24pt` 环形进度条。
    var remainingProgress: Double {
        guard totalDuration > 0 else { return 0 }
        let remaining = max(0, totalDuration - elapsed)
        return min(1.0, max(0.0, remaining / totalDuration))
    }

    /// 向上取整后的剩余整数秒数（如 5 → 4 → 3 → 2 → 1），便于每次跳秒触发 `0.12s` 数字淡入。
    var remainingSeconds: Int {
        max(1, Int(ceil(max(0, totalDuration - elapsed))))
    }
}

/// 全局单槽可撤销吐司状态机（对齐方案 B 规范第 4.3 & 4.4 节）：
/// - 普通提示默认展示 `3.0s`；
/// - 带「撤销」按钮的破坏性操作默认展示 `5.0s`（VoiceOver 开启时自动放宽至 `8.0s`）；
/// - 屏幕同一时刻只显示 1 条：新消息到来前会先结算旧消息，杜绝多条重叠遮挡页面；
/// - 每条可撤销项内部自带 `hasSettled` 幂等互斥锁：无论通过倒计时到期、划走、被新 Toast 顶替、
///   App 退到后台还是退出登录，`onUndo` 与 `onCommit` 严格二选一且至多只会被执行一次。
@MainActor
final class AppUndoToastStore: ObservableObject {
    /// 合并版第 4.3 节规定的标准展示时长常量。
    static let defaultInfoDuration: TimeInterval = 3.0
    static let defaultUndoDuration: TimeInterval = 5.0
    static let voiceOverUndoDuration: TimeInterval = 8.0
    /// 环形倒计时刷新步长（50ms / 20Hz），在视觉顺滑与 CPU 占用间取得平衡。
    static let defaultTickInterval: TimeInterval = 0.05

    /// 当前正在显示的 Toast；为 `nil` 时根层宿主不占位、不拦截任何触摸。
    @Published private(set) var current: AppUndoToastState?

    private final class ActiveEntry {
        let id: UUID
        let message: String
        let kind: AppUndoToastState.Kind
        let totalDuration: TimeInterval
        var elapsed: TimeInterval = 0
        /// 幂等互斥锁：确保同一条记录的 `onUndo` 和 `onCommit` 永远不会重复或同时执行。
        var hasSettled = false
        let onUndo: (() -> Void)?
        let onCommit: (() -> Void)?

        init(
            id: UUID,
            message: String,
            kind: AppUndoToastState.Kind,
            totalDuration: TimeInterval,
            onUndo: (() -> Void)?,
            onCommit: (() -> Void)?
        ) {
            self.id = id
            self.message = message
            self.kind = kind
            self.totalDuration = totalDuration
            self.onUndo = onUndo
            self.onCommit = onCommit
        }

        var state: AppUndoToastState {
            AppUndoToastState(
                id: id,
                message: message,
                kind: kind,
                totalDuration: totalDuration,
                elapsed: elapsed
            )
        }
    }

    private var activeEntry: ActiveEntry?
    private var timerToken: (any AppUndoToastCancellable)?
    private let scheduler: any AppUndoToastScheduling
    private let tickInterval: TimeInterval
    private let isVoiceOverRunning: () -> Bool
    private let announce: (String) -> Void
    private let triggerHaptic: (AppHapticKind) -> Void

    init(
        scheduler: (any AppUndoToastScheduling)? = nil,
        tickInterval: TimeInterval = AppUndoToastStore.defaultTickInterval,
        isVoiceOverRunning: @escaping () -> Bool = { UIAccessibility.isVoiceOverRunning },
        announce: @escaping (String) -> Void = { message in
            UIAccessibility.post(notification: .announcement, argument: message)
        },
        triggerHaptic: @escaping (AppHapticKind) -> Void = { kind in
            // Swift 中参数默认值闭包默认处于 nonisolated 同步上下文，不能直接同步调用标注了 @MainActor 的 AppHaptics.trigger；
            // 这里通过 Task { @MainActor in ... } 显式切回主线程（主 actor）后再触发触觉反馈，
            // 既满足严格并发检查，又不改变 init 对外签名和单元测试注入方式。
            Task { @MainActor in
                _ = AppHaptics.trigger(kind)
            }
        }
    ) {
        self.scheduler = scheduler ?? SystemUndoToastScheduler()
        self.tickInterval = max(0.01, tickInterval)
        self.isVoiceOverRunning = isVoiceOverRunning
        self.announce = announce
        self.triggerHaptic = triggerHaptic
    }

    /// 展示一条普通轻提示（默认 3.0s，无撤销按钮）。
    func showInfo(
        _ message: String,
        duration: TimeInterval = AppUndoToastStore.defaultInfoDuration
    ) {
        present(
            message: message,
            kind: .info,
            duration: max(0.5, duration),
            haptic: .soft,
            onUndo: nil,
            onCommit: nil
        )
    }

    /// 展示一条轻量错误提示（默认 3.0s，常用于后台延迟提交失败后告知用户已回滚）。
    func showError(
        _ message: String,
        duration: TimeInterval = AppUndoToastStore.defaultInfoDuration
    ) {
        present(
            message: message,
            kind: .error,
            duration: max(0.5, duration),
            haptic: .error,
            onUndo: nil,
            onCommit: nil
        )
    }

    /// 展示一条带「撤销」按钮的延迟确认吐司（默认 5.0s；VoiceOver 开启时自动放宽至 8.0s）。
    /// - Parameters:
    ///   - message: 操作描述（如「已删除对话」）。
    ///   - actionTitle: 撤销按钮文案，默认「撤销」。
    ///   - duration: 基础撤销窗口，默认 `5.0s`。
    ///   - onUndo: 用户在窗口内点击「撤销」时执行一次（用于回滚界面状态）。
    ///   - onCommit: 倒计时到期、划走、被新吐司顶替、退后台或登出时执行一次（用于提交真正删除）。
    func showUndo(
        _ message: String,
        actionTitle: String = "撤销",
        duration: TimeInterval = AppUndoToastStore.defaultUndoDuration,
        onUndo: @escaping () -> Void,
        onCommit: @escaping () -> Void
    ) {
        let resolvedDuration = isVoiceOverRunning()
            ? max(duration, Self.voiceOverUndoDuration)
            : max(0.5, duration)
        present(
            message: message,
            kind: .undo(actionTitle: actionTitle),
            duration: resolvedDuration,
            haptic: .warning,
            onUndo: onUndo,
            onCommit: onCommit
        )
    }

    /// 用户点击「撤销」按钮：取消倒计时，幂等触发一次 `onUndo`，并发出成功触觉反馈。
    func performUndo() {
        guard let entry = activeEntry, entry.state.isUndoable else { return }
        settleCurrent(asUndo: true)
    }

    /// 用户主动向下或向左划走 Toast：默认立刻提交待执行操作（`commit: true`），避免操作被遗忘。
    func dismiss(commit: Bool = true) {
        guard activeEntry != nil else { return }
        if commit {
            settleCurrent(asUndo: false)
        } else {
            // 仅取消展示但不触发任何回调（保留给极少数显式重置场景）。
            stopTimer()
            activeEntry?.hasSettled = true
            activeEntry = nil
            current = nil
        }
    }

    /// 在 App 退入后台或用户登出销毁根容器前调用：立即把未到期的延迟删除提交完毕，防止丢失操作。
    func flushPendingCommits() {
        guard activeEntry != nil else { return }
        settleCurrent(asUndo: false)
    }

    private func present(
        message: String,
        kind: AppUndoToastState.Kind,
        duration: TimeInterval,
        haptic: AppHapticKind,
        onUndo: (() -> Void)?,
        onCommit: (() -> Void)?
    ) {
        // 单槽队列规则：新消息进来前，先立即结算上一条未到期的操作，确保旧操作不会默默蒸发。
        if activeEntry != nil {
            settleCurrent(asUndo: false)
        }

        let entry = ActiveEntry(
            id: UUID(),
            message: message,
            kind: kind,
            totalDuration: duration,
            onUndo: onUndo,
            onCommit: onCommit
        )
        activeEntry = entry
        current = entry.state

        triggerHaptic(haptic)
        if case .undo(let actionTitle) = kind {
            announce("\(message)，可点击\(actionTitle)")
        } else {
            announce(message)
        }

        let targetID = entry.id
        timerToken = scheduler.scheduleRepeating(interval: tickInterval) { [weak self] in
            self?.handleTick(expectedID: targetID, delta: self?.tickInterval ?? Self.defaultTickInterval)
        }
    }

    private func handleTick(expectedID: UUID, delta: TimeInterval) {
        guard let entry = activeEntry, entry.id == expectedID, !entry.hasSettled else {
            return
        }
        entry.elapsed = min(entry.totalDuration, entry.elapsed + delta)
        if entry.elapsed + 1e-6 >= entry.totalDuration {
            settleCurrent(asUndo: false)
        } else {
            current = entry.state
        }
    }

    private func settleCurrent(asUndo: Bool) {
        stopTimer()
        guard let entry = activeEntry else {
            current = nil
            return
        }
        activeEntry = nil
        current = nil
        guard !entry.hasSettled else { return }
        entry.hasSettled = true

        if asUndo {
            triggerHaptic(.success)
            entry.onUndo?()
        } else {
            entry.onCommit?()
        }
    }

    private func stopTimer() {
        timerToken?.cancel()
        timerToken = nil
    }

    deinit {
        timerToken?.cancel()
    }
}

// MARK: - SwiftUI Environment 与底部避让 Preference 注入

/// 使用 `EnvironmentKey` 而非强制 `@EnvironmentObject` 注入可选 `AppUndoToastStore`：
/// - 生产环境在 `RootTabView` 根层注入登录会话级实例；
/// - 独立单元测试或预览挂载子视图时默认为 `nil`，子视图可优雅降级直接执行，不会因缺环境对象而崩溃。
private struct AppUndoToastEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppUndoToastStore? = nil
}

extension EnvironmentValues {
    var appUndoToast: AppUndoToastStore? {
        get { self[AppUndoToastEnvironmentKey.self] }
        set { self[AppUndoToastEnvironmentKey.self] = newValue }
    }
}

/// 子页面向根层 `AppUndoToastHost` 上报额外底部避让高度的 PreferenceKey（例如聊天详情页避让输入栏）。
/// 多子视图同时上报时取最大值，保证悬浮吐司绝不盖住底部输入框或操作按钮。
struct AppUndoToastBottomInsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

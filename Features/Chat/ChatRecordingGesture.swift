import Foundation

/// 聊天录音纯值手势状态机（不依赖 SwiftUI、麦克风或网络，供单元测试直接驱动坐标与时长验证）：
/// 方案 B 第 4.3 节完整录音闭环：
/// - 长按开录（`.pressing`）
/// - 左滑取消（`dx <= -84pt`，扣除 `12pt` 死区连续输出 `cancelProgress: 0...1`；达 `-120pt` 立即触发自动取消）
/// - 垂直上滑锁定免提长录（`dy <= -68pt && |dx| <= 48pt`，仅在真正开始录音阶段允许锁定，进入 `.locked` 后单向锁定，手指松开不中断）
/// - 右上滑转文字（兼容既有 `y <= -40 && x / width > 0.6` 与 `dy <= -40 && dx > 48pt`）
/// - 严守 1 秒最短（`1_000ms`）与 120 秒最长（`120_000ms`）硬守卫。
struct ChatRecordingGesture: Equatable {
    enum State: Equatable { case idle, pressing, cancelZone, transcribeZone, locked, send }
    enum Action: Equatable { case discard, transcribe, send }

    static let minimumDurationMs = 1_000
    static let maximumDurationMs = 120_000

    /// 方案 B 手势轴向防误触与阈值常量（单位：pt）。
    static let deadzone: Double = 12
    static let cancelThreshold: Double = 84
    static let autoCancelThreshold: Double = 120
    static let lockThreshold: Double = 68
    static let lockHorizontalTolerance: Double = 48
    static let cancelAxisSlope: Double = 1.15

    private(set) var state: State = .idle
    /// 左滑取消连续归一化跟手进度（`0...1`），供 UI 用 `Tokens.Motion.tracking` 平滑驱动左滑取消轨。
    private(set) var cancelProgress: Double = 0
    /// 上滑锁定连续归一化跟手进度（`0...1`），供 UI 用 `Tokens.Motion.tracking` 平滑驱动悬浮锁头胶囊。
    private(set) var lockProgress: Double = 0
    /// 是否达到左滑极限（`-120pt`），通知业务模型立即触发自动取消录音。
    private(set) var didTriggerAutoCancel = false

    /// 手指仍在按住且未锁定免提的状态。
    var isHolding: Bool { state == .pressing || state == .cancelZone || state == .transcribeZone }
    /// 是否已进入上滑锁定免提长录态。
    var isLocked: Bool { state == .locked }
    /// 是否处于任意活跃录音手势态（按住中或已锁定免提）。
    var isActive: Bool { isHolding || isLocked }

    mutating func begin() {
        guard !isActive else { return }
        state = .pressing
        cancelProgress = 0
        lockProgress = 0
        didTriggerAutoCancel = false
    }

    /// 兼容既有坐标签名：坐标相对于“按住说话”按钮左上角（顶边为 0，左右各占宽度 40%）。
    /// 保留本入口确保历史手势测试与既有上滑区域行为 100% 兼容。
    mutating func move(x: Double, y: Double, width: Double) {
        guard isHolding, x.isFinite, y.isFinite, width.isFinite, width > 0 else { return }
        didTriggerAutoCancel = false
        if y > -40 {
            state = .pressing
            cancelProgress = 0
            lockProgress = 0
        } else if x / width < 0.4 {
            state = .cancelZone
            cancelProgress = 1
            lockProgress = 0
        } else if x / width > 0.6 {
            state = .transcribeZone
            cancelProgress = 0
            lockProgress = 0
        } else {
            state = .pressing
            cancelProgress = 0
            lockProgress = 0
        }
    }

    /// 方案 B 双轴跟手追踪入口：结合按钮相对坐标 `(x, y, width)` 与按下瞬间的手指位移 `(dx, dy)`，
    /// 精确区分左滑取消轨、垂直上滑锁定轴与右上滑转文字区。
    /// - Parameter allowsLock: 仅当 `phase == .recording` 时为 `true`；权限等待阶段必须为 `false`，严禁提前锁定。
    mutating func move(
        x: Double,
        y: Double,
        width: Double,
        dx: Double,
        dy: Double,
        allowsLock: Bool
    ) {
        // 锁定态单向不可逆：一旦落锁，后续手指晃动不再改变状态。
        guard isHolding,
              x.isFinite, y.isFinite, width.isFinite, width > 0,
              dx.isFinite, dy.isFinite else { return }

        didTriggerAutoCancel = false

        // 1. 左滑取消轴（扣除 12pt 死区，且水平位移主导 `|dx| > |dy| * 1.15`）
        if dx < -Self.deadzone && abs(dx) > abs(dy) * Self.cancelAxisSlope {
            let distance = -dx
            let progress = min(1, max(0, (distance - Self.deadzone) / (Self.cancelThreshold - Self.deadzone)))
            cancelProgress = progress
            lockProgress = 0
            if distance >= Self.autoCancelThreshold {
                state = .cancelZone
                didTriggerAutoCancel = true
            } else if distance >= Self.cancelThreshold {
                state = .cancelZone
            } else {
                state = .pressing
            }
            return
        }

        // 2. 垂直上滑锁定轴（扣除 12pt 死区，且水平偏移在 ±48pt 容差内）
        if dy < -Self.deadzone && abs(dx) <= Self.lockHorizontalTolerance {
            let distance = -dy
            let progress = min(1, max(0, (distance - Self.deadzone) / (Self.lockThreshold - Self.deadzone)))
            lockProgress = progress
            cancelProgress = 0
            if allowsLock && progress >= 1 {
                state = .locked
                lockProgress = 1
                cancelProgress = 0
            } else {
                state = .pressing
            }
            return
        }

        // 3. 右上滑转文字区（兼容既有右上 40% 区域与 `dy <= -40 && dx > 48`）
        if (dy <= -40 && dx > Self.lockHorizontalTolerance) || (y <= -40 && x / width > 0.6) {
            state = .transcribeZone
            cancelProgress = 0
            lockProgress = 0
            return
        }

        // 4. 兼容既有左上角取消区（`y <= -40 && x / width < 0.4`）
        if y <= -40 && x / width < 0.4 {
            state = .cancelZone
            cancelProgress = 1
            lockProgress = 0
            return
        }

        // 5. 回到死区或中心按住区，自然归位 `.pressing`
        state = .pressing
        cancelProgress = 0
        lockProgress = 0
    }

    /// 便捷纯位移驱动入口（供单元测试直接以手指位移 `(dx, dy)` 验证左滑取消与上滑锁定）。
    mutating func move(dx: Double, dy: Double, allowsLock: Bool) {
        move(x: 100 + dx, y: dy, width: 200, dx: dx, dy: dy, allowsLock: allowsLock)
    }

    /// 手指松开时调用：
    /// - 若已进入 `.locked` 免提长录态，松手返回 `nil`（继续录音，不结束）；
    /// - 否则按既有规则结算按住动作。
    mutating func releaseHoldIfNeeded(durationMs: Int) -> Action? {
        guard !isLocked else { return nil }
        return finish(durationMs: durationMs, timedOut: false)
    }

    /// 锁定态显式按钮终结入口（取消 / 转文字 / 停止并发送）：
    /// 严守最短时长防线——点击「停止并发送」或「转文字」时，若真实硬件时长不足 1 秒一律判 `.discard`。
    mutating func finishLocked(action: Action, durationMs: Int) -> Action? {
        guard isLocked else { return nil }
        let resolved: Action
        if action == .discard {
            resolved = .discard
        } else if durationMs < Self.minimumDurationMs {
            resolved = .discard
        } else {
            resolved = action
        }
        state = resolved == .send ? .send : .idle
        cancelProgress = 0
        lockProgress = 0
        didTriggerAutoCancel = false
        return resolved
    }

    /// 通用终结入口：120 秒上限（无论是按住中还是已锁定免提）均强制结束为语音发送；1 秒以内的短按不上传。
    /// 手势终态先写入，重复收到松手或计时回调时返回 `nil`，避免发出两条回合。
    mutating func finish(durationMs: Int, timedOut: Bool = false) -> Action? {
        let allowsTimeoutFinish = isLocked && (timedOut || durationMs >= Self.maximumDurationMs)
        guard isHolding || allowsTimeoutFinish else { return nil }
        let action: Action
        if durationMs < Self.minimumDurationMs { action = .discard }
        else if timedOut || durationMs >= Self.maximumDurationMs { action = .send }
        else if state == .cancelZone { action = .discard }
        else if state == .transcribeZone { action = .transcribe }
        else { action = .send }
        state = action == .send ? .send : .idle
        cancelProgress = 0
        lockProgress = 0
        didTriggerAutoCancel = false
        return action
    }

    mutating func reset() {
        state = .idle
        cancelProgress = 0
        lockProgress = 0
        didTriggerAutoCancel = false
    }
}

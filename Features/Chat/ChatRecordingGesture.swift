import Foundation

/// 纯状态机不依赖 SwiftUI、麦克风或网络，测试可以直接输入手指坐标和录音时长。
/// 与 Web recordingGesture.ts 对齐：按钮上方 40 点才进入选择区，左右各占宽度的 40%。
struct ChatRecordingGesture {
    enum State: Equatable { case idle, pressing, cancelZone, transcribeZone, send }
    enum Action: Equatable { case discard, transcribe, send }
    private(set) var state: State = .idle
    static let minimumDurationMs = 1_000
    static let maximumDurationMs = 120_000

    var isHolding: Bool { state == .pressing || state == .cancelZone || state == .transcribeZone }

    mutating func begin() {
        guard !isHolding else { return }
        state = .pressing
    }

    /// 坐标必须相对于“按住说话”按钮；按钮自身顶边为 0，不随浮层出现而移动。
    mutating func move(x: Double, y: Double, width: Double) {
        guard isHolding, x.isFinite, y.isFinite, width.isFinite, width > 0 else { return }
        if y > -40 { state = .pressing }
        else if x / width < 0.4 { state = .cancelZone }
        else if x / width > 0.6 { state = .transcribeZone }
        else { state = .pressing }
    }

    /// 与 Web 一样，120 秒上限强制结束为语音发送；1 秒以内的短按不上传。
    /// 手势终态先写入，重复收到松手或计时回调时返回 nil，避免发出两条回合。
    mutating func finish(durationMs: Int, timedOut: Bool = false) -> Action? {
        guard isHolding else { return nil }
        let action: Action
        if durationMs < Self.minimumDurationMs { action = .discard }
        else if timedOut || durationMs >= Self.maximumDurationMs { action = .send }
        else if state == .cancelZone { action = .discard }
        else if state == .transcribeZone { action = .transcribe }
        else { action = .send }
        state = action == .send ? .send : .idle
        return action
    }

    mutating func reset() { state = .idle }
}

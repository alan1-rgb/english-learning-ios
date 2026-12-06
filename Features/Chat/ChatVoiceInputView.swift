import SwiftUI
import UIKit

/// 父输入栏负责语音／键盘切换；这里仅提供占满剩余宽度的长按按钮及录音反馈。
@MainActor
struct ChatVoiceInputView: View {
    @ObservedObject var model: ChatVoiceInputModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var pulse = false

    private let buttonHeight: CGFloat = 52
    private var isCancelling: Bool { model.gesture.state == .cancelZone }
    private var recordingColor: Color { isCancelling ? .red : Tokens.Colors.primary }

    var body: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            // 松手后的操作放进真实布局，保证重试、设置按钮都在父视图的可点击范围内。
            // 录音中则只画浮层，不因为波形或提示文字挪动正在追踪的按钮。
            if !model.isHolding && (model.phase == .processing || model.message != nil || model.file != nil || model.permissionDenied) {
                statusPanel
            }
            ChatHoldToTalkButton(model: model)
                .frame(maxWidth: .infinity)
                .frame(height: buttonHeight)
                .overlay(alignment: .bottom) {
                    if model.isHolding {
                        recordingPanel
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, buttonHeight + Tokens.Spacing.sm)
                            .allowsHitTesting(false)
                    }
                }
        }
            .zIndex(1)
            .onAppear { updatePulse() }
            .onChange(of: model.phase) { _ in updatePulse() }
            .onChange(of: reduceMotion) { _ in updatePulse() }
            .accessibilityIdentifier("chat.voice.input")
    }

    private var recordingPanel: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            if model.phase == .permission {
                ProgressView("等待麦克风权限…")
                    .tint(Tokens.Colors.primary)
                Text("允许后继续按住说话；松开会取消本次录音。")
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            } else {
                Text(releaseHint)
                    .fontWeight(.semibold)
                    .foregroundStyle(recordingColor)
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    target(symbol: "xmark", title: "取消", color: .red,
                           selected: isCancelling)
                    recordingMeter
                    target(symbol: "text.bubble", title: "转文字", color: Tokens.Colors.primary,
                           selected: model.gesture.state == .transcribeZone)
                }
                Text("向上滑动选择 · 最长 \(ChatRecordingGesture.maximumDurationMs / 1_000) 秒")
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
        }
        .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline)
        .padding(Tokens.Spacing.sm)
        .frame(maxWidth: .infinity)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.card)
                .stroke(recordingColor.opacity(0.25), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.voice.recording")
    }

    private var releaseHint: String {
        switch model.gesture.state {
        case .cancelZone: return "松开取消录音"
        case .transcribeZone: return "松开转文字，可编辑后发送"
        default: return "松开发送语音"
        }
    }

    private func target(symbol: String, title: String, color: Color, selected: Bool) -> some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(selected ? (isCancelling ? Color.white : Tokens.Colors.onPrimary) : color)
                .frame(width: 52, height: 52)
                .background(selected ? color : color.opacity(0.12), in: Circle())
                .overlay { Circle().stroke(color.opacity(selected ? 1 : 0.3), lineWidth: 1) }
                .scaleEffect(selected && !reduceMotion ? 1.1 : 1)
            Text(title).foregroundStyle(color)
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : Tokens.Motion.standard, value: selected)
    }

    private var recordingMeter: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            HStack(spacing: 1) {
                // 柱高只使用模型的真实音量样本。减少动态效果时保持静态短柱，时长仍正常更新。
                ForEach(Array(model.levels.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(recordingColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: reduceMotion ? 8 : 4 + CGFloat(level) * 32)
                }
            }
            .frame(height: 52)
            .padding(.horizontal, Tokens.Spacing.xxs)
            .background {
                // 两秒呼吸光晕仅提示正在录音，不表示音量或上传进度。
                RoundedRectangle(cornerRadius: Tokens.Radius.button)
                    .fill(recordingColor.opacity(0.10))
                    .scaleEffect(pulse && !reduceMotion ? 1.06 : 1)
                    .opacity(pulse && !reduceMotion ? 1 : 0.5)
                    .animation(pulse && !reduceMotion ? Tokens.Motion.recordingPulse.repeatForever(autoreverses: true) : nil,
                               value: pulse)
            }
            .animation(reduceMotion ? nil : Tokens.Motion.standard, value: model.levels)
            .accessibilityHidden(true)
            Text(LessonTimeline.timeText(milliseconds: model.durationMs))
                .monospacedDigit()
                .foregroundStyle(recordingColor)
                .accessibilityLabel("录音时长 \(model.durationMs / 1_000) 秒")
        }
        .frame(maxWidth: .infinity)
    }

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if model.phase == .processing {
                ProgressView("正在上传录音 / 转写…")
                    .tint(Tokens.Colors.primary)
            }
            if let message = model.message {
                Text(message)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .accessibilityIdentifier("chat.voice.message")
            }
            if model.file != nil && !model.isBusy {
                // 文件是否存在决定是否提供操作；是否允许重试仍由模型的回合门控决定。
                HStack(spacing: Tokens.Spacing.md) {
                    Button("重试") { model.retry() }
                        .disabled(!model.canRetry)
                        .accessibilityIdentifier("chat.voice.retry")
                    Button("丢弃录音", role: .destructive) { model.discard() }
                        .accessibilityIdentifier("chat.voice.discard")
                }
                .buttonStyle(.bordered)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            if model.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("前往设置开启麦克风") { openURL(url) }
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .accessibilityIdentifier("chat.voice.settings")
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .tint(Tokens.Colors.primary)
        .padding(Tokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
    }

    private func updatePulse() {
        // 系统运行时切换“减少动态效果”也要停止循环动画，而不只在首次出现时读取设置。
        pulse = model.phase == .recording && !reduceMotion
    }
}

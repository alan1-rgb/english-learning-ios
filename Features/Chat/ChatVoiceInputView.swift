import SwiftUI
import UIKit

/// 输入栏只保留录音按钮及松手后的操作；全屏反馈由页面根部的 ChatRecordingOverlay 展示。
/// 两者观察同一个模型即可同步，不要在开始录音时把按钮搬到覆盖层里，否则 UIKit 会丢失触摸。
@MainActor
struct ChatVoiceInputView: View {
    @ObservedObject var model: ChatVoiceInputModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            // 提示放在按钮上方，父输入栏按底边对齐时，提示出现或收起不会改变按钮底边。
            // 条件分支只控制提示，下面的 UIKit 按钮始终留在同一个结构位置，不随录音状态重建。
            if !model.isHolding && (model.phase == .processing || model.message != nil || model.file != nil || model.permissionDenied) {
                statusPanel
                    .padding(.bottom, Tokens.Spacing.xs)
            }
            ChatHoldToTalkButton(model: model)
                .frame(maxWidth: .infinity)
                .frame(height: ChatHoldToTalkButton.height)
        }
        .accessibilityIdentifier("chat.voice.input")
    }

    private var statusPanel: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if model.phase == .processing {
                ProgressView("正在上传录音 / 转写…")
                    .tint(Tokens.Colors.primary)
            }
            if let message = model.message {
                Text(message)
                    .foregroundStyle(Tokens.Colors.textPrimary)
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
    }
}

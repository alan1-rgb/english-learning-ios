import SwiftUI

/// 「对话选项」底部面板触发的导航动作。
/// 点击后先收起当前 sheet，等系统转场结束后再执行跳转或打开「选择对话场景」sheet，
/// 防止 iOS 同一帧内同时关闭与弹出两个模态视图导致展示失败。
enum ChatOptionPendingAction {
    case switchScenario
    case showHistory
    case openSpeakingTasks
}

/// 聊天详情页的「对话选项」五行底部抽屉（严格对应原型 `chatMore`）。
/// 将原本散落在横向滚动顶栏里的入口收拢为清晰五行：
/// 1. 切换场景
/// 2. 显示回复翻译（开关；后端尚无独立译文字段，标注未验收）
/// 3. 自动朗读回复（开关；保留首次默认开启，与顶栏喇叭按钮实时同步）
/// 4. 历史对话
/// 5. 口语任务
@MainActor
struct ChatOptionsSheet: View {
    let canSwitchScenario: Bool
    @Binding var showReplyTranslation: Bool
    @Binding var autoReadReplies: Bool
    let onSelectAction: (ChatOptionPendingAction) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    // 第 1 行：切换场景
                    navigationRow(
                        icon: "bubble.left.and.bubble.right",
                        title: "切换场景",
                        disabled: !canSwitchScenario,
                        identifier: "chat.options.switchScenario"
                    ) {
                        onSelectAction(.switchScenario)
                    }

                    rowDivider

                    // 第 2 行：显示回复翻译（后端 ChatTurn 无独立译文字段，仅做开关位置与本机偏好）
                    Toggle(isOn: $showReplyTranslation) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("显示回复翻译")
                                .fontWeight(.medium)
                                .foregroundStyle(Tokens.Colors.textPrimary)
                            Text("当前服务暂未返回独立译文（未验收）")
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
                        }
                    }
                    .toggleStyle(AppToggleStyle())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 53)
                    .accessibilityIdentifier("chat.options.showTranslation")

                    rowDivider

                    // 第 3 行：自动朗读回复（与顶栏自动朗读图标双向绑定，默认开启）
                    Toggle(isOn: $autoReadReplies) {
                        Text("自动朗读回复")
                            .fontWeight(.medium)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                    }
                    .toggleStyle(AppToggleStyle())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 53)
                    .accessibilityIdentifier("chat.options.autoRead")

                    rowDivider

                    // 第 4 行：历史对话
                    navigationRow(
                        icon: "clock",
                        title: "历史对话",
                        disabled: false,
                        identifier: "chat.options.history"
                    ) {
                        onSelectAction(.showHistory)
                    }

                    rowDivider

                    // 第 5 行：口语任务
                    navigationRow(
                        icon: "mic.fill",
                        title: "口语任务",
                        disabled: false,
                        identifier: "chat.options.speakingTasks"
                    ) {
                        onSelectAction(.openSpeakingTasks)
                    }
                }
                .background(Tokens.Colors.card,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
        }
        .background(Tokens.Colors.background)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        // 使用系统半屏高度并显示顶部拖动手柄，兼顾辅助大字号可上拉扩展。
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// 面板顶部标题行：左「对话选项」，右 44×44 关闭 `×` 按钮。
    private var header: some View {
        HStack(alignment: .center) {
            Text("对话选项")
                .designFont(18, relativeTo: .headline, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .padding(.leading, 18)
        .padding(.trailing, 10)
    }

    /// 带左侧 40×40 圆角图标块和右侧箭头的选项行，最小高度 53pt。
    private func navigationRow(icon: String, title: String, disabled: Bool,
                               identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Tokens.Spacing.sm) {
                ChatIconTile(systemName: icon)
                Text(title)
                    .fontWeight(.medium)
                    .foregroundStyle(disabled
                                     ? Tokens.Colors.textPrimary.opacity(0.35)
                                     : Tokens.Colors.textPrimary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Tokens.Colors.textPrimary.opacity(disabled ? 0.25 : 0.45))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 53, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityIdentifier(identifier)
    }

    /// 1pt 细分隔线，严格使用 Speaker `border` 令牌。
    private var rowDivider: some View {
        Rectangle()
            .fill(Tokens.Colors.border)
            .frame(height: 1)
            .padding(.horizontal, 14)
    }
}

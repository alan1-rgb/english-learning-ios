import SwiftUI

/// 保留登录页的单列结构与品牌文案，按钮、输入框和卡片采用 Speaker 共用组件。
@MainActor
struct LoginView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var session: AuthSession
    @State private var username = ""
    @State private var password = ""
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case username, password
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text("拾词 · 每天一点英语")
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                        .tracking(1)
                        .foregroundStyle(palette.accentText.color)
                    Text("欢迎回来。")
                        .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .bold)
                        .accessibilityAddTraits(.isHeader)
                    Text("按自己的节奏，慢慢积累。")
                        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                        // 浅色模式下 textSecondary（#D7D7D7）在白底上对比度仅 1.44:1，
                        // 改用全站可读辅助色 textTertiary（#68736A，对比度 4.98:1）满足 WCAG AA 标准。
                        .foregroundStyle(palette.textSecondary.color)
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                    if let message = session.errorMessage {
                        // 图标和文本共同说明错误，不只依赖颜色，便于色觉障碍和 VoiceOver 用户理解。
                        Label(message, systemImage: "exclamationmark.circle")
                            .designFont(Tokens.Typography.labelSize, relativeTo: .callout)
                            .foregroundStyle(palette.textPrimary.color)
                            .padding(Tokens.Spacing.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                            .accessibilityIdentifier("login.error")
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        TextField("请输入用户名", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focusedField, equals: .username)
                            .onSubmit { focusedField = .password }
                            // 字段名称交给共用样式绘制，标签到输入框的间距统一为实测 4pt。
                            .speakerInputStyle(label: "用户名")
                            .accessibilityLabel("用户名")
                            .accessibilityIdentifier("login.username")
                        Text("使用注册时的用户名登录。")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            // 卡片底色 #F8F8F8 上使用 textTertiary 可达 4.69:1 对比度，保证辅助说明清晰可读。
                            .foregroundStyle(palette.textSecondary.color)
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        SecureField("请输入密码", text: $password)
                            .textContentType(.password)
                            .submitLabel(.go)
                            .focused($focusedField, equals: .password)
                            .onSubmit { submit() }
                            // SecureField 继续由系统掩码；共用样式只处理标签、留白和边框。
                            .speakerInputStyle(label: "密码")
                            .accessibilityLabel("密码")
                            .accessibilityIdentifier("login.password")
                        Text("密码中的空格会保留。")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            // 与用户名提示统一使用可读辅助文字色，避免浅灰叠浅灰导致看不清。
                            .foregroundStyle(palette.textSecondary.color)
                    }
                    Button(action: submit) {
                        HStack(spacing: Tokens.Spacing.xs) {
                            if session.isSubmitting {
                                // 按钮外观交给 AppButtonStyle；自绘加载圈仍需显式传入颜色，
                                // 因为 AppProgressViewStyle 不会自动读取按钮样式设置的 tint。
                                ProgressView().progressViewStyle(AppProgressViewStyle(tint: palette.onPrimary.color))
                            }
                            Text(session.isSubmitting ? "正在登录…" : "登录")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    // 主按钮统一处理尺寸和明暗色；提交中的禁用条件仍使用原来的 session 状态。
                    .buttonStyle(.appPrimary)
                    .accessibilityIdentifier("login.submit")
                }
                .disabled(session.isSubmitting)
                // 普通卡片使用统一灰色表面；不再为登录页单独叠加旧主题的透明描边。
                .glassCard(.login)
            }
            .foregroundStyle(palette.textPrimary.color)
            .frame(maxWidth: 440)
            .padding(.horizontal, Tokens.Spacing.lg)
            .padding(.vertical, Tokens.Spacing.xxl)
            .frame(maxWidth: .infinity)
        }
        // 滚动容器会避让键盘，小屏和大字号都可以滚动到登录按钮。
        .scrollDismissesKeyboard(.interactively)
        .appPageCanvas(grouped: true)
        .onDisappear { password = "" }
    }

    private func submit() {
        guard !session.isSubmitting else { return }
        focusedField = nil
        Task { await session.login(username: username, password: password) }
    }
}

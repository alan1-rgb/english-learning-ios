import SwiftUI

/// 对齐 Web 移动登录页的单列结构、品牌文案与绿色按钮；间距和颜色沿用已有设计令牌。
@MainActor
struct LoginView: View {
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
                        .foregroundStyle(Tokens.Colors.primary)
                    Text("欢迎回来。")
                        .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .bold)
                        .accessibilityAddTraits(.isHeader)
                    Text("按自己的节奏，慢慢积累。")
                        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                    if let message = session.errorMessage {
                        // 图标和文本共同说明错误，不只依赖颜色，便于色觉障碍和 VoiceOver 用户理解。
                        Label(message, systemImage: "exclamationmark.circle")
                            .designFont(Tokens.Typography.labelSize, relativeTo: .callout)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .padding(Tokens.Spacing.sm)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Tokens.Colors.background, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                            .accessibilityIdentifier("login.error")
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        fieldLabel("用户名")
                        TextField("请输入用户名", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focusedField, equals: .username)
                            .onSubmit { focusedField = .password }
                            .loginInputStyle()
                            .accessibilityLabel("用户名")
                            .accessibilityIdentifier("login.username")
                        Text("使用注册时的用户名登录。")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        fieldLabel("密码")
                        SecureField("请输入密码", text: $password)
                            .textContentType(.password)
                            .submitLabel(.go)
                            .focused($focusedField, equals: .password)
                            .onSubmit { submit() }
                            .loginInputStyle()
                            .accessibilityLabel("密码")
                            .accessibilityIdentifier("login.password")
                        Text("密码中的空格会保留。")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                    }
                    Button(action: submit) {
                        HStack(spacing: Tokens.Spacing.xs) {
                            if session.isSubmitting {
                                // 自绘加载样式显式接收前景色，保持主色按钮上的白色圆环可见。
                                ProgressView().progressViewStyle(AppProgressViewStyle(tint: Tokens.Colors.onPrimary))
                            }
                            Text(session.isSubmitting ? "正在登录…" : "登录")
                                .designFont(Tokens.Typography.bodySize, relativeTo: .body, weight: .semibold)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundStyle(Tokens.Colors.onPrimary)
                        .background(Tokens.Colors.primary, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("login.submit")
                }
                .disabled(session.isSubmitting)
                .padding(Tokens.Spacing.md)
                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .overlay {
                    RoundedRectangle(cornerRadius: Tokens.Radius.card)
                        .stroke(Tokens.Colors.textTertiary.opacity(0.25), lineWidth: 1)
                }
            }
            .foregroundStyle(Tokens.Colors.textPrimary)
            .frame(maxWidth: 440)
            .padding(.horizontal, Tokens.Spacing.lg)
            .padding(.vertical, Tokens.Spacing.xxl)
            .frame(maxWidth: .infinity)
        }
        // 滚动容器会避让键盘，小屏和大字号都可以滚动到登录按钮。
        .scrollDismissesKeyboard(.interactively)
        .background(Tokens.Colors.background.ignoresSafeArea())
        .onDisappear { password = "" }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .designFont(Tokens.Typography.labelSize, relativeTo: .callout, weight: .semibold)
    }

    private func submit() {
        guard !session.isSubmitting else { return }
        focusedField = nil
        Task { await session.login(username: username, password: password) }
    }
}

private extension View {
    /// Web 输入框至少 48px 高；使用最小高度而非固定高度，允许辅助大字号自然增高。
    func loginInputStyle() -> some View {
        self
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .padding(.horizontal, Tokens.Spacing.sm)
            .padding(.vertical, Tokens.Spacing.xs)
            .frame(minHeight: 48)
            .background(Tokens.Colors.background, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.button)
                    .stroke(Tokens.Colors.textTertiary.opacity(0.6), lineWidth: 1)
            }
    }
}

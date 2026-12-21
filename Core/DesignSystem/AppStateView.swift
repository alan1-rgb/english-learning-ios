import SwiftUI

/// 全站统一的页面状态组件（对齐原型 `states`：加载中 / 空状态 / 失败重试）。
/// 颜色全部取自 Speaker 令牌（Core/DesignSystem/Tokens.swift），字体沿用系统 SF Pro 与 Dynamic Type，
/// 不写死任何原型色，也不包含网络请求或假数据逻辑。
struct AppStateView: View {
    /// 组件支持的三种状态形态。
    enum Kind {
        /// 首次加载或整块刷新中的占位态：上方缺口圆环，下方居中提示文。
        case loading(message: String)
        /// 无数据或引导空状态：圆角浅蓝图标块 + 加粗主标题 + 辅助说明 + 可选操作按钮。
        case empty(
            symbol: String,
            title: String,
            message: String,
            actionTitle: String? = nil,
            actionDisabled: Bool = false,
            actionIdentifier: String? = nil,
            action: (() -> Void)? = nil
        )
        /// 加载失败与重试状态：圆角浅红图标块 + 加粗主标题 + 真实错误说明 + 可选重试按钮。
        case error(
            symbol: String = "arrow.counterclockwise",
            title: String = "暂时无法加载",
            message: String,
            actionTitle: String? = "重试",
            isRetrying: Bool = false,
            actionIdentifier: String? = nil,
            action: (() -> Void)? = nil
        )
    }

    let kind: Kind
    /// 是否包裹一层 `Tokens.Colors.card` 圆角灰卡。
    /// 在原生 `List` 列表行内部使用时，行背景本身已是 `Tokens.Colors.card`，可传 `false` 避免双重灰卡嵌套。
    let inCard: Bool
    /// 紧凑尺寸开关：用于首页子区块或设置页账号卡片等局部区域，避免标准 230pt 最小高度撑开多区块页面。
    let compact: Bool
    /// 按钮默认使用原型次按钮（`.appSecondary`）；极少数以新建为主操作的空态可传 `true` 切为 `.appPrimary`。
    let usesPrimaryAction: Bool

    init(
        kind: Kind,
        inCard: Bool = true,
        compact: Bool = false,
        usesPrimaryAction: Bool = false
    ) {
        self.kind = kind
        self.inCard = inCard
        self.compact = compact
        self.usesPrimaryAction = usesPrimaryAction
    }

    /// 快捷构造：居中加载态。
    static func loading(
        message: String,
        inCard: Bool = true,
        compact: Bool = false
    ) -> AppStateView {
        AppStateView(kind: .loading(message: message), inCard: inCard, compact: compact)
    }

    /// 快捷构造：居中空状态。
    static func empty(
        symbol: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        actionDisabled: Bool = false,
        actionIdentifier: String? = nil,
        inCard: Bool = true,
        compact: Bool = false,
        usesPrimaryAction: Bool = false,
        action: (() -> Void)? = nil
    ) -> AppStateView {
        AppStateView(
            kind: .empty(
                symbol: symbol,
                title: title,
                message: message,
                actionTitle: actionTitle,
                actionDisabled: actionDisabled,
                actionIdentifier: actionIdentifier,
                action: action
            ),
            inCard: inCard,
            compact: compact,
            usesPrimaryAction: usesPrimaryAction
        )
    }

    /// 快捷构造：居中错误与重试状态。
    static func error(
        symbol: String = "arrow.counterclockwise",
        title: String = "暂时无法加载",
        message: String,
        actionTitle: String? = "重试",
        isRetrying: Bool = false,
        actionIdentifier: String? = nil,
        inCard: Bool = true,
        compact: Bool = false,
        usesPrimaryAction: Bool = false,
        action: (() -> Void)? = nil
    ) -> AppStateView {
        AppStateView(
            kind: .error(
                symbol: symbol,
                title: title,
                message: message,
                actionTitle: actionTitle,
                isRetrying: isRetrying,
                actionIdentifier: actionIdentifier,
                action: action
            ),
            inCard: inCard,
            compact: compact,
            usesPrimaryAction: usesPrimaryAction
        )
    }

    /// 标准卡片最小高度对齐原型 `.empty` 的 230pt；紧凑子区块缩为 140pt。
    private var minimumHeight: CGFloat { compact ? 140 : 230 }
    /// 内边距：标准态 20pt（Tokens.Spacing.lg），紧凑态 16pt（Tokens.Spacing.md）。
    private var containerPadding: CGFloat { compact ? Tokens.Spacing.md : Tokens.Spacing.lg }
    /// 图标块尺寸：标准态 60×60 圆角 20pt，紧凑态 48×48 圆角 16pt。
    private var iconTileSize: CGFloat { compact ? 48 : 60 }
    private var iconTileRadius: CGFloat { compact ? Tokens.Radius.card : 20 }
    private var iconFontSize: CGFloat { compact ? 20 : 26 }

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: minimumHeight)
            .padding(containerPadding)
            .background {
                if inCard {
                    RoundedRectangle(cornerRadius: Tokens.Radius.card)
                        .fill(Tokens.Colors.card)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch kind {
        case .loading(let message):
            VStack(spacing: Tokens.Spacing.sm) {
                // 不向 ProgressView 传标题，让 AppProgressViewStyle 的缺口圆环单独居中显示在上方。
                ProgressView()
                    .progressViewStyle(AppProgressViewStyle())
                Text(message)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(message)
            .accessibilityValue("正在加载")

        case let .empty(symbol, title, message, actionTitle, actionDisabled, actionIdentifier, action):
            VStack(spacing: Tokens.Spacing.sm) {
                iconTile(
                    symbol: symbol,
                    foreground: Tokens.Colors.primary,
                    background: Tokens.Colors.surfaceBlue
                )
                titleAndMessage(title: title, message: message, isError: false)
                if let actionTitle, let action {
                    actionButton(
                        title: actionTitle,
                        disabled: actionDisabled,
                        identifier: actionIdentifier,
                        action: action
                    )
                }
            }

        case let .error(symbol, title, message, actionTitle, isRetrying, actionIdentifier, action):
            VStack(spacing: Tokens.Spacing.sm) {
                iconTile(
                    symbol: symbol,
                    foreground: Tokens.Colors.error,
                    background: Tokens.Colors.error.opacity(0.12)
                )
                titleAndMessage(title: title, message: message, isError: true)
                if let actionTitle, let action {
                    actionButton(
                        title: actionTitle,
                        disabled: isRetrying,
                        identifier: actionIdentifier,
                        action: action
                    )
                }
            }
        }
    }

    /// 居中圆角图标块：纯装饰图标，对 VoiceOver 隐藏以避免重复朗读。
    private func iconTile(symbol: String, foreground: Color, background: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: iconFontSize, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: iconTileSize, height: iconTileSize)
            .background(background, in: RoundedRectangle(cornerRadius: iconTileRadius, style: .continuous))
            .accessibilityHidden(true)
    }

    /// 加粗主标题 + 居中辅助说明：大字号下使用 fixedSize(vertical: true) 保证完整换行不裁切。
    private func titleAndMessage(title: String, message: String, isError: Bool) -> some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            Text(title)
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !message.isEmpty {
                Text(message)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(isError ? Tokens.Colors.error : Tokens.Colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// 操作按钮：默认遵循原型使用 `.appSecondary`，保留自定义 accessibilityIdentifier 以便 UI 测试定位。
    @ViewBuilder
    private func actionButton(
        title: String,
        disabled: Bool,
        identifier: String?,
        action: @escaping () -> Void
    ) -> some View {
        let baseButton = Button(title, action: action)
            .disabled(disabled)
            .padding(.top, Tokens.Spacing.xxs)

        if usesPrimaryAction {
            if let identifier {
                baseButton
                    .buttonStyle(.appPrimary)
                    .accessibilityIdentifier(identifier)
            } else {
                baseButton.buttonStyle(.appPrimary)
            }
        } else {
            if let identifier {
                baseButton
                    .buttonStyle(.appSecondary)
                    .accessibilityIdentifier(identifier)
            } else {
                baseButton.buttonStyle(.appSecondary)
            }
        }
    }
}

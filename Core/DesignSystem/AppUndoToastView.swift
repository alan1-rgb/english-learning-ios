import SwiftUI
import UIKit

/// 挂在 `RootTabView` 内容区之上、`ChatRecordingOverlay` 之下的全局吐司宿主：
/// - 当 `store.current == nil` 时完全不占位且不拦截点击；
/// - 结合 `bottomInset` 自动悬浮在底部胶囊栏或聊天输入栏上方，避免遮挡输入与导航控件；
/// - 严格遵循 `accessibilityReduceMotion` 与 `accessibilityReduceTransparency` 无障碍降级策略。
@MainActor
struct AppUndoToastHost: View {
    @ObservedObject var store: AppUndoToastStore
    /// 来自子页的额外底部避让高度（如聊天详情页输入栏高度）。
    var bottomInset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let toast = store.current {
                AppUndoToastView(
                    state: toast,
                    onUndo: { store.performUndo() },
                    onDismissSwipe: { store.dismiss(commit: true) }
                )
                .id(toast.id)
                .transition(toastTransition)
                .padding(.horizontal, Tokens.Spacing.md)
                .padding(.bottom, Tokens.Spacing.sm + max(0, bottomInset))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .appAnimation(
            reduceMotion ? nil : Tokens.Motion.cardExpand,
            value: store.current?.id,
            reduceMotion: reduceMotion
        )
        .allowsHitTesting(store.current != nil)
    }

    private var toastTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: .bottom).combined(with: .opacity)
    }
}

/// 方案 B 底部悬浮撤销吐司视觉条（对齐合并版 2.2 / 2.3 / 3.2 / 4.3 / 6.2）：
/// - 外框圆角直接使用 B1 令牌 `Tokens.Radius.floating`（`24pt`）与 `.continuous` 连续曲率；
/// - 正常态使用条件 `.thinMaterial` + `Tokens.Colors.floatingSurface`，开启「降低透明度」时退回不透明纯色表面
///   （浅色 `#F2F2F7` / 深色 `#252525`），保证明暗双模文字均满足 WCAG AA 可读性；
/// - 左侧 `24×24pt` 环形倒计时进度圈 + 居中剩余秒数（每次跳秒执行 `0.12s` 淡入）；
/// - 支持向下或向左拖动划走并立即结算提交，未达阈值时由 `Tokens.Motion.interactive` 弹簧回弹复位。
@MainActor
struct AppUndoToastView: View {
    /// 「降低透明度」开启时的不透明兜底底色（浅色 `#F2F2F7` / 深色 `#252525`），与合并版 2.3 节一致。
    static let opaqueFallbackLight = ThemeColorSpec(hex: 0xF2F2F7)
    static let opaqueFallbackDark = ThemeColorSpec(hex: 0x252525)

    let state: AppUndoToastState
    let onUndo: () -> Void
    let onDismissSwipe: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var dragOffset: CGSize = .zero

    private var toastShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Tokens.Radius.floating, style: Tokens.Radius.cornerStyle)
    }

    /// 划走手势：向下拖动 > 28pt 或向左拖动 > 48pt 即刻触发结算划走，否则用交互弹簧回弹。
    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                let clampedX = min(0, value.translation.width)
                let clampedY = max(0, value.translation.height)
                // 只响应主导方向（向下或向左），避免斜向拖拽发飘。
                let targetOffset = abs(clampedX) > clampedY
                    ? CGSize(width: clampedX, height: 0)
                    : CGSize(width: 0, height: clampedY)
                withAppAnimation(Tokens.Motion.tracking, reduceMotion: reduceMotion) {
                    dragOffset = targetOffset
                }
            }
            .onEnded { value in
                if value.translation.height > 28 || value.translation.width < -48 {
                    onDismissSwipe()
                } else {
                    withAppAnimation(Tokens.Motion.interactive, reduceMotion: reduceMotion) {
                        dragOffset = .zero
                    }
                }
            }
    }

    var body: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            leadingIndicator

            Text(state.message)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .medium)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let actionTitle = state.actionTitle {
                Button(action: onUndo) {
                    Text(actionTitle)
                        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .semibold)
                        .foregroundStyle(Tokens.Colors.accentText)
                        .padding(.horizontal, Tokens.Spacing.xs)
                        .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(actionTitle)
                .accessibilityIdentifier("app.undoToast.undo")
            }
        }
        .padding(.leading, Tokens.Spacing.md)
        .padding(.trailing, state.isUndoable ? Tokens.Spacing.xs : Tokens.Spacing.md)
        .padding(.vertical, state.isUndoable ? Tokens.Spacing.xxs : Tokens.Spacing.sm)
        .frame(minHeight: 52)
        .background { toastBackground }
        .clipShape(toastShape)
        .overlay {
            toastShape.strokeBorder(
                Tokens.Colors.separator,
                lineWidth: Tokens.Separator.hairlineWidth(displayScale: displayScale)
            )
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.12),
            radius: 14,
            x: 0,
            y: 6
        )
        .offset(dragOffset)
        .gesture(dismissGesture)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("app.undoToast")
    }

    /// 左侧状态图标或 `24×24pt` 环形倒计时指示器。
    @ViewBuilder
    private var leadingIndicator: some View {
        switch state.kind {
        case .undo:
            ZStack {
                Circle()
                    .stroke(Tokens.Colors.separator, lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(state.remainingProgress))
                    .stroke(
                        Tokens.Colors.accentText,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .appAnimation(
                        reduceMotion ? nil : .linear(duration: AppUndoToastStore.defaultTickInterval),
                        value: state.remainingProgress,
                        reduceMotion: reduceMotion
                    )

                Text("\(state.remainingSeconds)")
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption2, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .id(state.remainingSeconds)
                    .appNumericTextTransition(reduceMotion: reduceMotion)
                    .appAnimation(
                        Tokens.Motion.undoDigit,
                        value: state.remainingSeconds,
                        reduceMotion: reduceMotion
                    )
            }
            .frame(width: 24, height: 24)
            .accessibilityLabel("剩余 \(state.remainingSeconds) 秒")
            .accessibilityIdentifier("app.undoToast.countdown")

        case .info:
            Image(systemName: "info.circle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Tokens.Colors.accentText)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)

        case .error:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Tokens.Colors.error)
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }

    /// 严格执行合并版 2.3 节无障碍透明度降级：
    /// - 正常态：`.thinMaterial` 叠 `Tokens.Colors.floatingSurface`；
    /// - `accessibilityReduceTransparency == true`：关闭毛玻璃，退回不透明纯色（浅 `#F2F2F7` / 深 `#252525`）。
    @ViewBuilder
    private var toastBackground: some View {
        if AppMotionPolicy.usesFloatingMaterial(reduceTransparency: reduceTransparency) {
            ZStack {
                toastShape.fill(.thinMaterial)
                toastShape.fill(Tokens.Colors.floatingSurface)
            }
        } else {
            let opaque = colorScheme == .dark ? Self.opaqueFallbackDark.color : Self.opaqueFallbackLight.color
            toastShape.fill(opaque)
        }
    }
}

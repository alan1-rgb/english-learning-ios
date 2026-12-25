import SwiftUI

/// 把手势状态转为展示数据；这里不决定发送动作，真正的松手/锁定结果仍由 ChatRecordingGesture 决定。
/// 单独保留这一层，测试可以检查文字、气泡宽度和可见性，不必访问麦克风或真实网络。
struct ChatRecordingPresentation: Equatable {
    enum Mode: Equatable { case voice, cancel, text, locked }

    let isVisible: Bool
    let isWaitingForPermission: Bool
    let isLocked: Bool
    let mode: Mode
    let durationText: String

    init(phase: ChatVoiceInputModel.Phase, state: ChatRecordingGesture.State, durationMs: Int) {
        let holding = state == .pressing || state == .cancelZone || state == .transcribeZone
        let locked = state == .locked && phase == .recording
        isVisible = (holding && (phase == .permission || phase == .recording)) || locked
        isWaitingForPermission = phase == .permission
        isLocked = locked
        // 权限阶段没有音频；即使手指提前滑到左右两侧，也先展示等待权限，不能声称正在转写或已锁定。
        if phase == .permission {
            mode = .voice
        } else if locked {
            mode = .locked
        } else if state == .cancelZone {
            mode = .cancel
        } else if state == .transcribeZone {
            mode = .text
        } else {
            mode = .voice
        }
        let seconds = min(ChatRecordingGesture.maximumDurationMs, max(0, durationMs)) / 1_000
        durationText = "\(seconds)″"
    }

    var releaseHint: String {
        if isWaitingForPermission { return "松开 取消" }
        switch mode {
        case .voice: return "松开 结束"
        case .cancel: return "松开 取消"
        case .text: return "松开 转文字"
        case .locked: return "已锁定录音"
        }
    }

    /// 取消态明显收窄，文字态留出整句宽度；小屏幕始终预留两侧边距。
    func bubbleWidth(availableWidth: CGFloat) -> CGFloat {
        let width = max(0, availableWidth - 2 * Tokens.Spacing.xl)
        switch mode {
        case .voice: return min(260, width * 0.82)
        case .cancel: return min(168, width * 0.54)
        case .text: return min(360, width)
        case .locked: return min(320, width * 0.90)
        }
    }

    // 在首个本地识别结果返回前显示真实等待状态；预览不作为最终发送文本。
    static let textPreviewFallback = "请继续说话…"
}

/// 在页面根部使用 .overlay { ChatRecordingOverlay(model: model.voice) }，模型须与输入按钮相同。
/// 覆盖层内部决定何时显示；始终保留原页面和按钮，不要用 if/else 或 fullScreenCover 替换它们。
/// ignoresSafeArea 只能扩展绘制范围，无法越过祖先裁剪或盖住更高层的兄弟 TabBar；
/// 要覆盖根底栏，应将本组件挂到同时包含聊天页和底栏的共同祖先上。
@MainActor
struct ChatRecordingOverlay: View {
    @ObservedObject var model: ChatVoiceInputModel
    /// 录音按钮在全局坐标系中的锚点矩形（默认 `.zero`，兼容独立单测直接传 `model`）。
    var anchorFrame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    private var presentation: ChatRecordingPresentation {
        ChatRecordingPresentation(phase: model.phase, state: model.gesture.state, durationMs: model.durationMs)
    }

    private var accent: Color {
        presentation.mode == .cancel ? Tokens.Colors.error : Tokens.Colors.primary
    }

    var body: some View {
        Group {
            if model.showsTextConfirmation {
                confirmation
            } else if presentation.isLocked {
                lockedOverlay
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            } else if presentation.isVisible {
                holdingOverlay
                    .transition(.opacity)
            }
        }
        .appAnimation(Tokens.Motion.contextMorph, value: presentation.mode, reduceMotion: reduceMotion)
        // 长按期间整层穿透，原 UIKit 控件继续收到松手；进入免提锁定态或确认页才接收按钮点击。
        // 这三种状态共用根层宿主，切换时不会移动底部输入栏。
        .allowsHitTesting(model.showsTextConfirmation || model.isLocked)
    }

    /// 长按录音态浮层：展示 Canvas 20Hz 实时波形、左滑取消跟手轨、悬浮锁头胶囊与 2.0s 呼吸光晕。
    private var holdingOverlay: some View {
        GeometryReader { geometry in
            let cancelProgress = model.gesture.cancelProgress
            let lockProgress = model.gesture.lockProgress
            let cancelOffsetX: CGFloat = reduceMotion ? 0 : CGFloat(-cancelProgress * 36)

            ZStack {
                // 渐变颜色都来自 Speaker 动态令牌；深色时底部自然变成深灰，而不是白色蒙层。
                LinearGradient(stops: [
                    .init(color: Tokens.Colors.background.opacity(0.35), location: 0),
                    .init(color: Tokens.Colors.background.opacity(0.94), location: 0.48),
                    .init(color: Tokens.Colors.card, location: 1)
                ], startPoint: .top, endPoint: .bottom)

                VStack(spacing: Tokens.Spacing.lg) {
                    bubble(availableWidth: geometry.size.width)
                        .offset(x: cancelOffsetX)
                        .appAnimation(Tokens.Motion.tracking, value: cancelProgress, reduceMotion: reduceMotion)
                        .frame(maxHeight: .infinity)
                        .padding(.top, geometry.safeAreaInsets.top + Tokens.Spacing.xl)

                    if !presentation.isWaitingForPermission {
                        lockCapsuleIndicator(progress: lockProgress)
                    }

                    targets
                        .padding(.horizontal, max(Tokens.Spacing.xxl, geometry.size.width * 0.13))

                    releaseSurface(
                        bottomInset: geometry.safeAreaInsets.bottom,
                        cancelProgress: cancelProgress
                    )
                    .frame(height: min(190, geometry.size.height * 0.25))
                }
            }
        }
        .ignoresSafeArea(.container)
        .accessibilityIdentifier("chat.voice.recording")
    }

    /// 上滑锁定免提长录浮层（对齐方案 B 8.2 节 & 4.4 节「必须保留显式停止按钮」）：
    /// - 顶部背景压暗（`Tokens.Colors.scrim`）突出底部锁定控制栏；
    /// - 中区展示实时时长、2.0s 呼吸光晕及可选本机实时转写预览；
    /// - 底部高对比锁定控制条提供显式「取消」、「转文字」与「停止并发送」按钮（触控区均 ≥ 44×44pt）。
    private var lockedOverlay: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Tokens.Colors.scrim
                    .ignoresSafeArea()

                VStack(spacing: Tokens.Spacing.lg) {
                    Spacer(minLength: geometry.safeAreaInsets.top + Tokens.Spacing.lg)

                    // 实时呼吸光晕 + 时长 + 可选本机转写预览气泡
                    VStack(spacing: Tokens.Spacing.md) {
                        ZStack {
                            AppRecordingPulseHalo(
                                isActive: model.phase == .recording,
                                level: model.currentLevel,
                                color: Tokens.Colors.primary,
                                baseSize: 64,
                                maxExpansion: 28
                            )
                            Circle()
                                .fill(Tokens.Colors.primaryFill)
                                .frame(width: 64, height: 64)
                                .overlay {
                                    Image(systemName: "lock.fill")
                                        .font(.system(size: 24, weight: .semibold))
                                        .foregroundStyle(Tokens.Colors.onPrimary)
                                }
                        }

                        Text(presentation.durationText)
                            .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .bold)
                            .monospacedDigit()
                            .appNumericTextTransition(reduceMotion: reduceMotion)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .accessibilityLabel("免提录音时长 \(model.durationMs / 1_000) 秒")

                        Text("已锁定免提录音 · 可松开手指继续说话")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                            .foregroundStyle(Tokens.Colors.textTertiary)

                        if !model.livePreview.isEmpty {
                            Text(String(model.livePreview.suffix(180)))
                                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                                .foregroundStyle(Tokens.Colors.textPrimary)
                                .multilineTextAlignment(.center)
                                .lineLimit(4)
                                .truncationMode(.head)
                                .padding(.horizontal, Tokens.Spacing.md)
                                .padding(.vertical, Tokens.Spacing.xs)
                                .background(
                                    Tokens.Colors.card,
                                    in: RoundedRectangle(cornerRadius: Tokens.Radius.button, style: Tokens.Radius.cornerStyle)
                                )
                                .accessibilityIdentifier("chat.voice.locked.preview")
                        }
                    }
                    .padding(Tokens.Spacing.lg)
                    .frame(maxWidth: min(360, max(240, geometry.size.width - Tokens.Spacing.xl * 2)))
                    .background { floatingCardBackground(cornerRadius: Tokens.Radius.floating) }
                    .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.floating, style: Tokens.Radius.cornerStyle))
                    .overlay {
                        RoundedRectangle(cornerRadius: Tokens.Radius.floating, style: Tokens.Radius.cornerStyle)
                            .strokeBorder(
                                Tokens.Colors.separator,
                                lineWidth: Tokens.Separator.hairlineWidth(displayScale: displayScale)
                            )
                    }

                    Spacer(minLength: Tokens.Spacing.md)

                    lockedControlBar(bottomInset: geometry.safeAreaInsets.bottom)
                }
            }
        }
        .ignoresSafeArea(.container)
        .accessibilityIdentifier("chat.voice.locked")
    }

    /// 锁定态底部免提控制栏：左「取消」、中实时 Canvas 波形、右「转文字」与显式「停止并发送」主按钮。
    private func lockedControlBar(bottomInset: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.floating, style: Tokens.Radius.cornerStyle)
        return VStack(spacing: Tokens.Spacing.sm) {
            HStack(spacing: Tokens.Spacing.sm) {
                // 左侧显式「取消」按钮（≥ 44×44pt）
                Button {
                    model.cancelLockedRecording()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Tokens.Colors.error)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                        .background(Tokens.Colors.error.opacity(0.12), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消录音")
                .accessibilityIdentifier("chat.voice.locked.cancel")

                // 中央实时 Canvas 20Hz 波形
                AppVoiceWaveformView(
                    levels: model.smoothedLevels,
                    tint: Tokens.Colors.primary,
                    height: 38
                )
                .frame(maxWidth: .infinity)

                // 右侧「转文字」按钮（≥ 44×44pt）
                Button {
                    model.finishLockedRecording(action: .transcribe)
                } label: {
                    Text("文")
                        .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                        .foregroundStyle(Tokens.Colors.accentText)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                        .background(Tokens.Colors.surfaceBlue, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止并转文字")
                .accessibilityIdentifier("chat.voice.locked.transcribe")

                // 最右侧显式「停止并发送」主按钮（≥ 44×44pt，Tokens.Colors.primaryFill）
                Button {
                    model.finishLockedRecording(action: .send)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(Tokens.Colors.onPrimary)
                        .frame(width: 48, height: 48)
                        .background(Tokens.Colors.primaryFill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止并发送语音")
                .accessibilityIdentifier("chat.voice.locked.send")
            }

            HStack {
                Text("取消")
                    .frame(width: Tokens.TabBar.minimumTouchSize)
                Spacer()
                Text("点击箭头立即停止并发送")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer()
                Text("转文字")
                    .frame(width: Tokens.TabBar.minimumTouchSize)
                Text("发送")
                    .frame(width: 48)
            }
            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
            .foregroundStyle(Tokens.Colors.textTertiary)
        }
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.top, Tokens.Spacing.md)
        .padding(.bottom, Tokens.Spacing.md)
        .background { floatingCardBackground(cornerRadius: Tokens.Radius.floating) }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                Tokens.Colors.separator,
                lineWidth: Tokens.Separator.hairlineWidth(displayScale: displayScale)
            )
        }
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.bottom, max(Tokens.Spacing.md, bottomInset + Tokens.Spacing.xs))
    }

    /// 上滑锁定悬浮锁头胶囊：随 `lockProgress`（0...1）经 `Tokens.Motion.tracking` 平滑上浮并强化填充。
    private func lockCapsuleIndicator(progress: Double) -> some View {
        let clamped = min(1, max(0, progress))
        let liftOffset: CGFloat = reduceMotion ? 0 : CGFloat(-clamped * 18)
        let isEngaged = clamped > 0.15
        let shape = Capsule()

        return HStack(spacing: Tokens.Spacing.xs) {
            Image(systemName: clamped >= 0.85 ? "lock.fill" : "lock.open.fill")
                .font(.system(size: 14, weight: .semibold))
            Text(isEngaged ? "继续上滑锁定免提" : "上滑锁定")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
        }
        .foregroundStyle(isEngaged ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
        .padding(.horizontal, Tokens.Spacing.md)
        .padding(.vertical, Tokens.Spacing.xs)
        .background {
            shape.fill(isEngaged ? Tokens.Colors.primary : Tokens.Colors.card)
        }
        .overlay {
            shape.strokeBorder(
                isEngaged ? Tokens.Colors.primary : Tokens.Colors.border,
                lineWidth: 1
            )
        }
        .offset(y: liftOffset)
        .appAnimation(Tokens.Motion.tracking, value: clamped, reduceMotion: reduceMotion)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("上滑锁定免提录音")
        .accessibilityIdentifier("chat.voice.lockHint")
    }

    @ViewBuilder
    private func floatingCardBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: Tokens.Radius.cornerStyle)
        if AppMotionPolicy.usesFloatingMaterial(reduceTransparency: reduceTransparency) {
            ZStack {
                shape.fill(.thinMaterial)
                shape.fill(Tokens.Colors.floatingSurface)
            }
        } else {
            let opaque = colorScheme == .dark
                ? AppUndoToastView.opaqueFallbackDark.color
                : AppUndoToastView.opaqueFallbackLight.color
            shape.fill(opaque)
        }
    }

    private func bubble(availableWidth: CGFloat) -> some View {
        VStack(spacing: Tokens.Spacing.md) {
            if presentation.isWaitingForPermission {
                ProgressView()
                    .tint(Tokens.Colors.onPrimary)
                    .accessibilityHidden(true)
                Text("等待录音与识别权限…")
                    .designFont(Tokens.Typography.bodySize, relativeTo: .body, weight: .semibold)
                Text("允许后继续按住说话")
                    .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline)
            } else {
                if presentation.mode != .text {
                    AppVoiceWaveformView(
                        levels: model.smoothedLevels,
                        tint: Tokens.Colors.onPrimary,
                        height: 44
                    )
                    Text(presentation.durationText)
                        .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .semibold)
                        .monospacedDigit()
                        .appNumericTextTransition(reduceMotion: reduceMotion)
                        .accessibilityLabel("录音时长 \(model.durationMs / 1_000) 秒")
                }
                if presentation.mode == .text {
                    // 只展示当前录音代次的本地预览；长录音保留末尾，避免文字撑出屏幕遮住操作目标。
                    Text(model.livePreview.isEmpty ? ChatRecordingPresentation.textPreviewFallback : String(model.livePreview.suffix(180)))
                        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                        .lineLimit(5)
                        .truncationMode(.head)
                        .accessibilityIdentifier("chat.voice.textPreview")
                } else if presentation.mode == .cancel {
                    Text(presentation.releaseHint)
                        .designFont(Tokens.Typography.bodySize, relativeTo: .body, weight: .semibold)
                }
            }
        }
        .foregroundStyle(Tokens.Colors.onPrimary)
        .multilineTextAlignment(.center)
        .padding(Tokens.Spacing.lg)
        .padding(.bottom, Tokens.Spacing.sm)
        .frame(width: presentation.bubbleWidth(availableWidth: availableWidth))
        .background(ChatRecordingBubbleShape().fill(accent))
        .appAnimation(Tokens.Motion.contextMorph, value: presentation.mode, reduceMotion: reduceMotion)
        .accessibilityElement(children: .combine)
    }

    /// 松手后才开启命中测试。转写未完成时可取消，完成后可编辑或明确确认发送。
    private var confirmation: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 24)
            ScrollView {
                Text(model.phase == .processing ? "正在转写…" : model.confirmationText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(24)
                    .padding(.bottom, 12)
                    .foregroundStyle(Tokens.Colors.onPrimary)
                    .background(ChatRecordingBubbleShape().fill(Tokens.Colors.primary))
            }
            .frame(maxHeight: 360)
            if let message = model.message {
                Text(message).foregroundStyle(Tokens.Colors.textPrimary)
                if model.phase == .failed {
                    Button("重新识别") { model.retry() }.disabled(!model.canRetry)
                }
            }
            Spacer(minLength: 16)
            HStack {
                confirmationAction("×", title: "取消") { model.cancelTextConfirmation() }
                Spacer()
                confirmationAction("文", title: "编辑文字") { model.editConfirmedText() }
                    .disabled(model.phase != .confirming)
            }
            Button { model.confirmText() } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(maxWidth: .infinity).frame(height: 56)
                    .foregroundStyle(Tokens.Colors.onPrimary)
                    .background(Tokens.Colors.primary, in: Capsule())
            }
            .disabled(model.phase != .confirming)
            .accessibilityLabel("确认发送")
            .accessibilityIdentifier("chat.voice.confirm")
        }
        .padding(28)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tokens.Colors.background.ignoresSafeArea())
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.voice.confirmation")
    }

    private func confirmationAction(_ symbol: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Text(symbol).font(.system(size: 26))
                    .frame(width: 64, height: 64)
                    .background(Tokens.Colors.card, in: Circle())
                Text(title).font(.system(size: 13))
            }
            .foregroundStyle(Tokens.Colors.textPrimary)
        }
    }

    private var targets: some View {
        HStack {
            target("↩", title: "取消", selected: presentation.mode == .cancel, color: Tokens.Colors.error)
            Spacer(minLength: Tokens.Spacing.xl)
            target("文", title: "转文字", selected: presentation.mode == .text, color: Tokens.Colors.primary)
        }
    }

    private func target(_ symbol: String, title: String, selected: Bool, color: Color) -> some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Text(symbol)
                .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .semibold)
                .foregroundStyle(selected ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
                .frame(width: 64, height: 64)
                .background(selected ? color : Tokens.Colors.background, in: Circle())
                .overlay { Circle().stroke(selected ? color : Tokens.Colors.border, lineWidth: 2) }
                .scaleEffect(selected && !reduceMotion ? 1.1 : 1)
            Text(title)
                .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline)
                .foregroundStyle(Tokens.Colors.textPrimary)
        }
        .appAnimation(Tokens.Motion.contextMorph, value: selected, reduceMotion: reduceMotion)
        // 图形不提供点击动作，辅助功能只读出目标名称和选择结果，不把它误报成可点击按钮。
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选择，松手执行" : "滑动到此侧选择")
    }

    private func releaseSurface(bottomInset: CGFloat, cancelProgress: Double) -> some View {
        let clampedCancel = min(1, max(0, cancelProgress))
        return ZStack {
            ChatRecordingArcShape().fill(
                presentation.mode == .cancel
                    ? Tokens.Colors.error.opacity(0.16)
                    : Tokens.Colors.surfaceBlue
            )

            // 消费 2.0s `Tokens.Motion.recordingPulse` 呼吸光晕，轻微映射实时音量（不代表识别进度）。
            AppRecordingPulseHalo(
                isActive: !presentation.isWaitingForPermission && presentation.mode != .cancel,
                level: model.currentLevel,
                color: accent,
                baseSize: 64,
                maxExpansion: 34
            )

            VStack(spacing: Tokens.Spacing.xs) {
                Text(presentation.releaseHint)
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                    .accessibilityIdentifier("chat.voice.releaseHint")
                Text(
                    presentation.isWaitingForPermission
                        ? "松开将取消本次录音"
                        : (clampedCancel > 0.15 ? "← 继续左滑取消录音" : "左滑取消 · 上滑锁定 · 右上转文字")
                )
                .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline)
                .offset(x: reduceMotion ? 0 : CGFloat(-clampedCancel * 24))
                .appAnimation(Tokens.Motion.tracking, value: clampedCancel, reduceMotion: reduceMotion)
            }
            .foregroundStyle(presentation.mode == .cancel ? Tokens.Colors.error : Tokens.Colors.textPrimary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, Tokens.Spacing.xl)
            .padding(.top, Tokens.Spacing.xl)
            .padding(.bottom, bottomInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 气泡由圆角主体和下方尖角组成；路径只负责绘制，不增加额外的触摸区域。
private struct ChatRecordingBubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let tipHeight: CGFloat = 12
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, rect.height - tipHeight))
        var path = Path(roundedRect: body, cornerRadius: Tokens.Radius.bubble, style: Tokens.Radius.cornerStyle)
        path.move(to: CGPoint(x: rect.midX - 12, y: body.maxY - 1))
        path.addLine(to: CGPoint(x: rect.midX + 8, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX + 12, y: body.maxY - 1))
        path.closeSubpath()
        return path
    }
}

/// 宽弧面延伸到屏幕两侧和底边，中间隆起；它是反馈背景，不会替换原输入胶囊。
private struct ChatRecordingArcShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let shoulder = min(64, rect.height * 0.45)
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + shoulder),
                          control: CGPoint(x: rect.midX, y: rect.minY - shoulder))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

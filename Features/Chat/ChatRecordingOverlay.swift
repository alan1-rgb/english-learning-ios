import SwiftUI

/// 把手势状态转为展示数据；这里不决定发送动作，真正的松手结果仍由 ChatRecordingGesture 决定。
/// 单独保留这一层，测试可以检查文字、气泡宽度和可见性，不必访问麦克风或真实网络。
struct ChatRecordingPresentation: Equatable {
    enum Mode: Equatable { case voice, cancel, text }

    let isVisible: Bool
    let isWaitingForPermission: Bool
    let mode: Mode
    let durationText: String

    init(phase: ChatVoiceInputModel.Phase, state: ChatRecordingGesture.State, durationMs: Int) {
        let holding = state == .pressing || state == .cancelZone || state == .transcribeZone
        isVisible = holding && (phase == .permission || phase == .recording)
        isWaitingForPermission = phase == .permission
        // 权限阶段没有音频；即使手指提前滑到左右两侧，也先展示等待权限，不能声称正在转写。
        mode = phase == .permission ? .voice : (state == .cancelZone ? .cancel : (state == .transcribeZone ? .text : .voice))
        let seconds = min(ChatRecordingGesture.maximumDurationMs, max(0, durationMs)) / 1_000
        durationText = "\(seconds)″"
    }

    var releaseHint: String {
        if isWaitingForPermission { return "松开 取消" }
        switch mode {
        case .voice: return "松开 结束"
        case .cancel: return "松开 取消"
        case .text: return "松开 转文字"
        }
    }

    /// 取消态明显收窄，文字态留出整句宽度；小屏幕始终预留两侧边距。
    func bubbleWidth(availableWidth: CGFloat) -> CGFloat {
        let width = max(0, availableWidth - 2 * Tokens.Spacing.xl)
        switch mode {
        case .voice: return min(260, width * 0.82)
        case .cancel: return min(168, width * 0.54)
        case .text: return min(360, width)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
            } else if presentation.isVisible {
                GeometryReader { geometry in
                    ZStack {
                        // 渐变颜色都来自 Speaker 动态令牌；深色时底部自然变成深灰，而不是白色蒙层。
                        LinearGradient(stops: [
                            .init(color: Tokens.Colors.background.opacity(0.35), location: 0),
                            .init(color: Tokens.Colors.background.opacity(0.94), location: 0.48),
                            .init(color: Tokens.Colors.card, location: 1)
                        ], startPoint: .top, endPoint: .bottom)

                        VStack(spacing: Tokens.Spacing.xl) {
                            bubble(availableWidth: geometry.size.width)
                                .frame(maxHeight: .infinity)
                                .padding(.top, geometry.safeAreaInsets.top + Tokens.Spacing.xl)

                            targets
                                .padding(.horizontal, max(Tokens.Spacing.xxl, geometry.size.width * 0.13))

                            releaseSurface(bottomInset: geometry.safeAreaInsets.bottom)
                                .frame(height: min(180, geometry.size.height * 0.24))
                        }
                    }
                }
                .ignoresSafeArea(.container)
                .accessibilityIdentifier("chat.voice.recording")
            }
        }
        // 长按期间整层穿透，原 UIKit 控件继续收到松手；松手后的确认页才接收按钮点击。
        // 这两种状态共用根层宿主，切换时不会移动底部输入栏。
        .allowsHitTesting(model.showsTextConfirmation)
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
                    waveform
                    Text(presentation.durationText)
                        .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .semibold)
                        .monospacedDigit()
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
        .animation(reduceMotion ? nil : Tokens.Motion.standard, value: presentation.mode)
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

    private var waveform: some View {
        HStack(spacing: 3) {
            // 柱高只取真实音量。减少动态效果时改为静态短柱，但秒数和手势状态仍实时更新。
            ForEach(Array(model.levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(Tokens.Colors.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: reduceMotion ? 8 : 4 + CGFloat(level) * 36)
            }
        }
        .frame(height: 44)
        .animation(reduceMotion ? nil : Tokens.Motion.standard, value: model.levels)
        .accessibilityHidden(true)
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
        .animation(reduceMotion ? nil : Tokens.Motion.standard, value: selected)
        // 图形不提供点击动作，辅助功能只读出目标名称和选择结果，不把它误报成可点击按钮。
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选择，松手执行" : "向上滑到此侧选择")
    }

    private func releaseSurface(bottomInset: CGFloat) -> some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Text(presentation.releaseHint)
                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                .accessibilityIdentifier("chat.voice.releaseHint")
            Text(presentation.isWaitingForPermission ? "松开将取消本次录音" : "上滑选择取消或转文字")
                .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline)
        }
        .foregroundStyle(presentation.mode == .cancel ? Tokens.Colors.error : Tokens.Colors.textPrimary)
        .multilineTextAlignment(.center)
        .padding(.horizontal, Tokens.Spacing.xl)
        .padding(.top, Tokens.Spacing.xl)
        .padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ChatRecordingArcShape().fill(Tokens.Colors.surfaceBlue))
    }
}

/// 气泡由圆角主体和下方尖角组成；路径只负责绘制，不增加额外的触摸区域。
private struct ChatRecordingBubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let tipHeight: CGFloat = 12
        let body = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, rect.height - tipHeight))
        var path = Path(roundedRect: body, cornerRadius: Tokens.Radius.bubble)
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

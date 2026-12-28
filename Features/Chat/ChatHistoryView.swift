import SwiftUI
import UIKit

/// AI 聊天详情页（对应原型 `chat` 页）：
/// 顶部固定四区工具栏，中间为消息与吸底待发图片滚动区，底部固定输入栏。
@MainActor
struct ChatHistoryView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @StateObject private var model: ChatHistoryModel
    @StateObject private var camera = ChatCameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appUndoToast) private var undoToast
    @EnvironmentObject private var session: AuthSession
    // UIKit 输入框通过 Binding 双向同步焦点，编辑重发可直接调起键盘。
    @State private var inputFocused = false
    @State private var pasteTask: Task<Void, Never>?
    @State private var pendingResendID: String?
    @State private var showsImageMenu = false
    @State private var showsOptions = false
    @State private var pendingOptionAction: ChatOptionPendingAction?
    @State private var showsSpeakingTasks = false
    @State private var dismissedNotice: String?
    @Environment(\.dismiss) private var dismiss
    // 导航栈可能保留已离开的视图；前台通知只能恢复当前可见会话，不能复活旧订阅。
    @State private var isVisible = false
    @State private var bubbleInsertion: ChatBubbleInsertion?
    // 失去有效上下文时只换绘制层，不重建消息或输入框，也不把旧弹簧带到下一次布局。
    @State private var bubblePaintEpoch = UUID()
    private let service: ChatService
    private let speakingTasksService: SpeakingTasksService
    private let switchScenario: () -> Void
    private let newConversation: () -> Void
    private let showHistory: () -> Void

    private var allowsBubbleMotion: Bool {
        isVisible && scenePhase == .active && !reduceMotion && !camera.showsCamera && !showsOptions && !showsSpeakingTasks
    }

    // 只判断这次提示对应的发送；已结束或被历史合并时直接换回静态画笔。
    private var validInsertionID: String? {
        guard let id = bubbleInsertion?.turnID, model.canPresentUserBubbleInsertion(id: id) else { return nil }
        return id
    }

    private func resetBubbleMotion() {
        bubbleInsertion = nil
        bubblePaintEpoch = UUID()
    }

    private func resolveInsertion(_ id: String, isInViewport: Bool) {
        guard var insertion = bubbleInsertion, insertion.turnID == id, !insertion.released else { return }
        guard isInViewport, allowsBubbleMotion, ContinuousClock.now < insertion.expiresAt,
              model.canPresentUserBubbleInsertion(id: id) else {
            bubbleInsertion = nil
            return
        }
        // 初始轮廓已参与当前布局；只改画笔的目标值，正文和滚动不继承这笔动画。
        insertion.released = true
        bubbleInsertion = insertion
    }

    private static let draftAnchorID = "chat.draft.anchor"

    init(model: ChatHistoryModel, service: ChatService, switchScenario: @escaping () -> Void,
         newConversation: @escaping () -> Void, showHistory: @escaping () -> Void) {
        self.service = service
        self.speakingTasksService = SpeakingTasksService(client: service.client)
        self.switchScenario = switchScenario
        self.newConversation = newConversation
        self.showHistory = showHistory
        _model = StateObject(wrappedValue: model)
    }

    /// 判断滚动区底部是否存在可见待发内容（图片附件、导入/相机提示或编辑重发录音卡）。
    private var hasVisibleDraftArea: Bool {
        ChatImageInputView.hasVisibleContent(model: model, camera: camera) || model.resendDraft != nil
    }

    /// 顶栏是否允许点击切换场景：会话已加载、当前无发送/录音占用、且未在请求相机权限。
    private var canSwitchScenario: Bool {
        model.conversation != nil && model.canEditResend && !camera.isRequestingPermission
    }

    /// 消息与待发图片滚动区：
    /// 用 GeometryReader 读取当前滚动视口高度，配合 `ChatPinnedDraftStack` 实现：
    /// - 对话较短且有待发图片时，待发区自动吸底贴近输入框；
    /// - 对话超过一屏时，待发区紧跟最后一条消息随列表自然滚动。
    private var historyContent: some View {
        GeometryReader { viewport in
            let turns = model.turns
            // 惰性地产生「稳定 ID + 索引」；逐字更新不会先复制全历史来查相邻项。
            let rows = turns.indices.lazy.map { ChatIndexedTurn(index: $0, id: turns[$0].id) }
            ScrollViewReader { proxy in
                ScrollView {
                    ChatPinnedDraftStack(
                        viewportHeight: viewport.size.height,
                        pinsDraftToBottom: hasVisibleDraftArea
                    ) {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                            if let conversation = model.conversation {
                                // 顶部居中会话时间与情景提示行，对应原型 `今天 09:41 · 情景练习`。
                                Text("\(ChatTimestamp.text(conversation.createdAt)) · 情景练习")
                                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                    .foregroundStyle(palette.textSecondary.color)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .padding(.top, 2)
                                    .padding(.bottom, 3)

                                if model.turns.isEmpty {
                                    AppStateView.empty(
                                        symbol: "bubble.left.and.bubble.right",
                                        title: "开始对话",
                                        message: "对话已创建，发送一句话开始交流。"
                                    )
                                }

                                LazyVStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                                    ForEach(rows) { row in
                                        let turn = turns[row.index]
                                        ChatTurnView(
                                            turn: turn,
                                            turnIndex: row.index,
                                            turns: turns,
                                            insertion: validInsertionID == turn.id ? bubbleInsertion : nil,
                                            paintEpoch: bubblePaintEpoch,
                                            allowsBubbleMotion: allowsBubbleMotion,
                                            viewportSize: viewport.size,
                                            resolveInsertion: resolveInsertion,
                                            model: model,
                                            service: service,
                                            lookAhead: session.readingPreferences.lookAhead,
                                            editResend: { requestResend(turn.id) },
                                            onExpandSuggestions: { id in
                                                // 展开建议区伴随克制触觉，并通过 withAppAnimation 尊重系统减弱动态效果。
                                                AppHaptics.click06()
                                                withAppAnimation(Tokens.Motion.standard, reduceMotion: reduceMotion) {
                                                    proxy.scrollTo(id, anchor: .bottom)
                                                }
                                            },
                                            onFillSuggestionUnavailable: {
                                                // 后端 ChatTurn.suggestion 无独立示范句字段，仅轻提示而不改写用户草稿。
                                                showTransientBanner("当前服务暂未提供独立示范句，无法自动填入")
                                            }
                                        )
                                        .id(turn.id)
                                    }
                                }
                            }

                            if let message = model.errorMessage {
                                AppStateView.error(
                                    title: "对话历史加载失败",
                                    message: message,
                                    actionTitle: "重试加载历史",
                                    isRetrying: model.isLoading,
                                    compact: model.conversation != nil
                                ) {
                                    Task { await model.load() }
                                }
                            } else if model.conversation == nil || model.isLoading {
                                AppStateView.loading(
                                    message: "正在读取对话历史…",
                                    compact: model.conversation != nil
                                )
                            }
                        }
                    } draft: {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            // 选择器宿主常驻，消息本身仍惰性加载；滚动历史不会卸载正在显示的相册或相机。
                            ChatImageInputView(model: model, camera: camera, service: service,
                                               showsSourceMenu: $showsImageMenu)
                            if model.resendDraft != nil {
                                HStack {
                                    Text("编辑文字重发 · 保留原录音")
                                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                    Spacer(minLength: Tokens.Spacing.xs)
                                    Button("移除录音") { model.removeResendAudio() }
                                        .disabled(model.isSending)
                                }
                                .speakerCard()
                            }
                        }
                        .id(Self.draftAnchorID)
                    }
                }
                .coordinateSpace(name: ChatBubbleInsertion.viewport)
                .onChange(of: viewport.size) { _ in resetBubbleMotion() }
                .refreshable { await model.load() }
                // 新轮次定位到最新气泡；流式正文变化也跟随底部，避免输入框遮住刚收到的内容。
                .onChange(of: model.turns.last?.id) { id in
                    if let id = id { proxy.scrollTo(id, anchor: .bottom) }
                }
                .onChange(of: model.turns.last?.reply) { _ in
                    if model.isSending, let id = model.turns.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
                // 新选或新粘贴图片时自动滚到底部待发区，确保缩略图立刻映入眼帘。
                .onChange(of: model.images.items.count) { count in
                    if count > 0 { proxy.scrollTo(Self.draftAnchorID, anchor: .bottom) }
                }
            }
        }
    }

    var body: some View {
        // 顶部工具栏和底部输入栏通过 safeAreaInset 为滚动内容实际留位；键盘出现时系统重新计算可见视口。
        historyContent
            .safeAreaInset(edge: .top, spacing: 0) { headerBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .overlay(alignment: .top) {
            // 全局诊断不属于任何轮次，放在顶栏下方的浮层，不参与底栏高度计算。
            if let notice = floatingNotice, notice != dismissedNotice {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        Text(notice)
                        Spacer(minLength: 8)
                        Button { dismissedNotice = notice } label: { Image(systemName: "xmark") }
                            .accessibilityLabel("关闭提示")
                    }
                    if model.voice.permissionDenied {
                        Link("前往设置开启麦克风", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                    Button("重新检查服务") {
                        Task { await model.refreshCapabilities(); await model.reading.refreshCapability() }
                    }
                }
                .font(.system(size: 13))
                .speakerCard()
                .padding(.horizontal, 12)
                .padding(.top, 52)
            }
        }
        .appPageCanvas()
        // 详情玻璃不能继承 RootTab 注入给底栏的背景采样源。
        .environment(\.glassBackdrop, nil)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        // 向根层 AppUndoToastHost 上报底部输入栏避让高度，确保轻提示悬浮在输入栏上方不遮挡操作。
        .preference(key: AppUndoToastBottomInsetKey.self, value: isVisible ? 72 : 0)
        // 自定义四区顶栏已包含返回与操作入口；隐藏系统栏，避免额外占用一整行高度。
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(isPresented: $showsSpeakingTasks) {
            SpeakingTasksView(service: speakingTasksService)
                .toolbar(.visible, for: .navigationBar)
        }
        .sheet(isPresented: $showsOptions, onDismiss: performPendingOptionAction) {
            ChatOptionsSheet(
                canSwitchScenario: canSwitchScenario,
                showReplyTranslation: Binding(
                    get: { model.replyPreferences.showReplyTranslation },
                    set: { model.replyPreferences.showReplyTranslation = $0 }
                ),
                autoReadReplies: Binding(
                    get: { model.replyPreferences.autoReadReplies },
                    set: { enabled in
                        model.replyPreferences.autoReadReplies = enabled
                        showTransientBanner(enabled ? "自动朗读已开启" : "自动朗读已关闭")
                    }
                ),
                onSelectAction: { action in
                    // 先记下动作并关闭当前抽屉，等系统完成关闭动画后再执行跳转或弹出新抽屉。
                    pendingOptionAction = action
                    showsOptions = false
                },
                onClose: { showsOptions = false }
            )
        }
        .confirmationDialog("替换当前输入草稿？", isPresented: Binding(
            get: { pendingResendID != nil }, set: { if !$0 { pendingResendID = nil } }
        ), titleVisibility: .visible) {
            Button("填入原消息") {
                if let id = pendingResendID { fillResend(id) }
                pendingResendID = nil
            }
            Button("取消", role: .cancel) { pendingResendID = nil }
        } message: {
            Text("当前草稿会替换为这条语音的文字、图片和原录音；原历史不变。")
        }
        .task {
            // 已取消的出现任务不能重新把离页视图标记为可见。
            guard !Task.isCancelled else { return }
            isVisible = true
            // 页面打开时只同步预读参数；自动队列仍由本端发送流程创建。
            model.readingLookAhead = session.readingPreferences.lookAhead
            if scenePhase == .active { await model.activate() }
        }
        .onReceive(model.userBubbleInsertions) { id in
            guard allowsBubbleMotion else { return }
            // 订阅不重放：页面进入时已有的轮次天然是静态基线。只给刚出现的轮次一次布局机会。
            bubbleInsertion = ChatBubbleInsertion(turnID: id)
        }
        .onChange(of: allowsBubbleMotion) { _ in resetBubbleMotion() }
        .onChange(of: layoutDirection) { _ in resetBubbleMotion() }
        .onChange(of: validInsertionID) { id in
            if id == nil { bubbleInsertion = nil }
        }
        .task(id: bubbleInsertion?.turnID) {
            // 惰性列表可能从未布局这条消息。到期只撤销入场资格，不用计时器结束弹簧。
            guard let offer = bubbleInsertion, !offer.released else { return }
            do { try await ContinuousClock().sleep(until: offer.expiresAt) } catch { return }
            if !Task.isCancelled, bubbleInsertion?.turnID == offer.turnID, bubbleInsertion?.released == false {
                bubbleInsertion = nil
            }
        }
        .onDisappear {
            resetBubbleMotion()
            // 相机是本页主动展示的全屏界面，不把这次遮挡当作退出会话。
            if !camera.showsCamera {
                isVisible = false
                camera.suspend()
                pasteTask?.cancel()
                pasteTask = nil
                inputFocused = false
                model.deactivate()
            }
        }
        .onChange(of: scenePhase) { phase in
            guard isVisible else { return }
            // 权限弹窗本身会短暂 inactive；手指松开仍由触摸控件取消，不能把弹窗误当成离页。
            if phase == .background {
                camera.suspend()
                pasteTask?.cancel()
                pasteTask = nil
                inputFocused = false
                model.deactivate()
            } else if phase == .inactive && model.voice.phase != .permission && !camera.isRequestingPermission {
                model.deactivate()
            } else if phase == .active {
                Task {
                    // 通知到任务执行之间也可能切页，再核对可见性，避免迟到的恢复任务重开旧连接。
                    guard isVisible, scenePhase == .active else { return }
                    await model.activate()
                }
            }
        }
        .onChange(of: model.voice.usesVoice) { usesVoice in inputFocused = !usesVoice && !showsImageMenu }
        .onChange(of: session.readingPreferences.lookAhead) { lookAhead in
            // 只更新下一轮的输入值，已经创建的朗读队列继续使用自己的快照。
            model.readingLookAhead = lookAhead
        }
        // 浮层画在 RootTabView，才能连同底部胶囊导航一起覆盖；按钮留在原处追踪同一次触摸。
        .preference(key: ChatRecordingOverlaySourceKey.self,
                    value: isVisible && model.voice.showsOverlay ? ChatRecordingOverlaySource(model: model.voice) : nil)
    }

    /// 固定四区顶栏（严格替换旧 7 项横向滚动栏）：
    /// 1. 返回（44×44） 2. 中间场景名+下箭头（点开选择场景） 3. 自动朗读开关（44×44，默认开） 4. 更多选项（44×44，打开「对话选项」五行面板）。
    private var headerBar: some View {
        ChatGlassChrome {
            HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(palette.accentText.color)
            .accessibilityLabel("返回")
            .accessibilityIdentifier("chat.back")

            Button(action: switchScenario) {
                HStack(spacing: 4) {
                    Text(model.conversation?.title ?? "AI 聊天")
                        .designFont(17, relativeTo: .headline, weight: .bold)
                        .foregroundStyle(palette.textPrimary.color)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textSecondary.color)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(!canSwitchScenario)
            .accessibilityLabel("切换对话场景：\(model.conversation?.title ?? "AI 聊天")")
            .accessibilityIdentifier("chat.switchScenario")

            // 顶栏喇叭按钮与「对话选项」里的开关共享同一个自动朗读偏好（首次默认开启）。
            Button {
                model.replyPreferences.autoReadReplies.toggle()
                showTransientBanner(model.replyPreferences.autoReadReplies ? "自动朗读已开启" : "自动朗读已关闭")
            } label: {
                Image(systemName: model.replyPreferences.autoReadReplies ? "speaker.wave.2" : "speaker.slash")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(palette.accentText.color)
            .accessibilityLabel("自动朗读回复")
            .accessibilityValue(model.replyPreferences.autoReadReplies ? "已开启" : "已关闭")
            .accessibilityIdentifier("chat.autoReadReplies")

            Button {
                inputFocused = false
                showsOptions = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(palette.accentText.color)
            .accessibilityLabel("对话选项")
            .accessibilityIdentifier("chat.options")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 9)
        .frame(minHeight: 48)
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    private var floatingNotice: String? {
        if model.voice.file == nil, let message = model.voice.message { return message }
        if let message = model.reading.notice { return message }
        if let message = model.syncNotice { return message }
        if let message = model.capabilityMessage { return message }
        if model.voice.usesVoice, let message = model.voiceCapabilityMessage { return message }
        if model.draft.utf16.count > model.maxTextLength { return "消息过长，请缩短后发送。" }
        return nil
    }

    /// 底部输入栏（对应原型 `.compose`）：
    /// 保留四项顺序：语音切换、输入框或真实按住说话胶囊、图片按钮和发送按钮；只有输入背景使用玻璃。
    private var composer: some View {
        let canToggleMode = !(model.voice.isBusy || model.voice.file != nil || !model.images.items.isEmpty
                              || model.images.isBusy || camera.isRequestingPermission || model.resendDraft != nil)
        let canOpenImages = !(model.voice.isBusy || model.images.isBusy || camera.isRequestingPermission)
        let canSubmit = model.canSend && !camera.isRequestingPermission

        return HStack(alignment: .bottom, spacing: 5) {
            // 1. 语音 / 键盘切换按钮（44×44）
            Button { model.voice.usesVoice.toggle() } label: {
                Image(systemName: model.voice.usesVoice ? "keyboard" : "mic.fill")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(canToggleMode
                                     ? palette.textPrimary.color
                                     : palette.textPrimary.color.opacity(0.35))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .background { Capsule().appGlassCapsule(interactive: false) }
            .disabled(!canToggleMode)
            .accessibilityLabel(model.voice.usesVoice ? "切换键盘输入" : "切换语音输入")
            .accessibilityIdentifier("chat.inputMode")

            // 2. 输入框或真实按住说话按钮（保留原有 45pt/22.5pt 胶囊录音链路不动）
            if model.voice.usesVoice {
                ChatVoiceInputView(model: model.voice)
            } else {
                ChatComposerTextView(text: $model.draft, isFocused: $inputFocused,
                                     onPasteImages: pasteImages)
                    // 保留原生多行编辑、中文组词和图片粘贴，不修改底层 UITextView 内部 inset。
                    .padding(.horizontal, 13)
                    .padding(.vertical, 10)
                    .frame(minHeight: ChatCompactLayout.composerHeight)
                    .overlay(alignment: .leading) {
                        if model.draft.isEmpty {
                            Text("用英语聊一聊…")
                                .designFont(Tokens.Typography.bodyTextLarge.size, relativeTo: .body)
                                .foregroundStyle(palette.textPrimary.color.opacity(0.45))
                                .padding(.horizontal, 13)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .background {
                        GeometryReader { field in
                            if field.size.height <= ChatCompactLayout.singleLineComposerMaximumHeight {
                                Capsule().appGlassCapsule(interactive: false)
                            } else {
                                let shape = RoundedRectangle(cornerRadius: ChatCompactLayout.composerRadius, style: .continuous)
                                shape.fill(palette.card.color)
                                    .overlay { shape.strokeBorder(palette.border.color, lineWidth: 1) }
                            }
                        }
                    }
            }

            // 3. 图片按钮（原型 `.photoButton`：44×44，浅蓝圆角 14pt 块 + 主色图标）
            Button {
                inputFocused = false
                model.voice.usesVoice = false
                showsImageMenu = true
            } label: {
                Image(systemName: "photo")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(palette.accentText.color.opacity(canOpenImages ? 1 : 0.4))
                    .frame(width: 44, height: 44)
                    .background(palette.surfaceBlue.color.opacity(canOpenImages ? 1 : 0.55),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .contentShape(Rectangle())
            }
            .disabled(!canOpenImages)
            .accessibilityLabel("添加图片")
            .accessibilityIdentifier("chat.images.add")

            // 4. 发送按钮（44×44 圆形主色按钮）
            Button { Task { await model.send() } } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(canSubmit
                                     ? palette.onPrimary.color
                                     : palette.textPrimary.color.opacity(0.35))
                    .frame(width: 44, height: 44)
                    .background(canSubmit ? palette.accentText.color : palette.card.color, in: Circle())
                    .contentShape(Circle())
            }
            .disabled(!canSubmit)
            .accessibilityLabel("发送消息")
            .accessibilityIdentifier("chat.send")
        }
        .buttonStyle(.plain)
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func performPendingOptionAction() {
        guard let action = pendingOptionAction else { return }
        pendingOptionAction = nil
        switch action {
        case .switchScenario:
            switchScenario()
        case .showHistory:
            showHistory()
        case .openSpeakingTasks:
            showsSpeakingTasks = true
        }
    }

    /// 收编原局部 `transientBanner` 到全局 3 秒 `AppUndoToast`，消除手写硬编码深色气泡。
    private func showTransientBanner(_ message: String) {
        undoToast?.showInfo(message)
    }

    private func requestResend(_ id: String) {
        guard model.canEditResend else { return }
        if !model.draft.isEmpty || !model.images.items.isEmpty || model.resendDraft != nil {
            pendingResendID = id
        } else {
            fillResend(id)
        }
    }

    private func fillResend(_ id: String) {
        if model.prepareResend(id: id) { inputFocused = true }
    }

    private func pasteImages(_ images: [UIImage]) {
        guard model.canSelectImages, !camera.isRequestingPermission else {
            model.images.message = "当前无法添加图片，请等待处理完成或检查看图服务。"
            return
        }
        // 与相册共用降采样、累计五张校验、上传状态和失败重试；粘贴不自动发送消息。
        pasteTask = Task {
            let imported = await model.images.importImages(count: images.count) { index in
                try ChatImagePayload.make(image: images[index])
            }
            guard imported, !Task.isCancelled else { return }
            await model.images.uploadPending()
        }
    }
}

private struct ChatIndexedTurn: Identifiable {
    let index: Int
    let id: String
}

/// 页面已经按会话隔离。这里只保存本端新轮次的视觉提示，不保存历史状态。
private struct ChatBubbleInsertion {
    static let viewport = "chat.history.bubbleViewport"
    let turnID: String
    // 这是等待首次布局的有效期，不是弹簧时长。迟到的惰性行以静态轮廓出现。
    let expiresAt = ContinuousClock.now.advanced(by: .milliseconds(200))
    var released = false
}

/// 只替换填色和边线。分组、方向或动效资格变化时，正文和控件仍保留原身份。
private struct ChatBubblePaintIdentity: Hashable {
    let epoch: UUID
    let rightToLeft: Bool
    let position: ChatBubblePosition
    var insertionID: String? = nil
    var failed = false
    var isStatic = false
}

/// 单轮对话（用户气泡 + AI 回复气泡）。
/// AI 回复左对齐并限制为 90% 宽；组位决定顶部辅角、底部辅角和指向左侧的短尾。
@MainActor
private struct ChatTurnView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @Environment(\.layoutDirection) private var layoutDirection
    let turn: ChatTurnState
    let turnIndex: Int
    let turns: [ChatTurnState]
    let insertion: ChatBubbleInsertion?
    let paintEpoch: UUID
    let allowsBubbleMotion: Bool
    let viewportSize: CGSize
    let resolveInsertion: (String, Bool) -> Void
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService
    let lookAhead: Bool
    let editResend: () -> Void
    let onExpandSuggestions: (String) -> Void
    let onFillSuggestionUnavailable: () -> Void
    @State private var copied = false

    private var isReading: Bool { model.reading.turnID == turn.id && model.reading.isReading }
    private var assistantPosition: ChatBubblePosition {
        ChatBubbleGrouping.position(at: turnIndex, speaker: .assistant, turns: turns)
    }
    // 开合状态只由建议按钮切换，刷新沿用原值。连点在同一画笔上重设目标，不等上一次动画完成。
    private var suggestionsProgress: CGFloat { turn.showsSuggestions ? 1 : 0 }

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            if !turn.hidesUserMessage || turn.status == .failed {
                // Swift 按存储属性的声明顺序生成初始化方法；即使写了参数名，
                // 也要先传气泡的组内位置和排版方向，再传模型、服务和重发操作。
                ChatUserBubble(
                    turn: turn,
                    position: ChatBubbleGrouping.position(at: turnIndex, speaker: .user, turns: turns),
                    direction: layoutDirection,
                    insertion: allowsBubbleMotion ? insertion : nil,
                    paintEpoch: paintEpoch,
                    viewportSize: viewportSize,
                    resolveInsertion: resolveInsertion,
                    model: model,
                    service: service,
                    editResend: editResend
                )
            }
            if !turn.isTranscribing && turn.status != .failed {
                ChatLeadingBubbleLayout {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        if turn.hidesUserMessage {
                            Text("历史中已有相同内容的新消息，原发送结果仍待确认。")
                                .foregroundStyle(palette.textPrimary.color)
                        }
                        if turn.status == .pending && model.isSending {
                            ChatWaitingView()
                        } else if !turn.reply.isEmpty {
                            ChatInlineTimestampText(text: turn.reply, timestamp: turn.createdAt, timeColor: palette.textSecondary.color)
                        } else if turn.status == .pending {
                            Text("AI 回复处理中，下拉刷新可查看最新状态。")
                        } else if turn.status == .done {
                            // 兼容已有空回复历史，不能只留下一个没有解释的空白 AI 气泡。
                            Text("暂无 AI 回复。")
                        }
                        if turn.status == .streaming {
                            Text("正在生成…")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                .foregroundStyle(palette.textSecondary.color)
                        }
                        if turn.status == .failed {
                            Text(turn.failureMessage ?? "此轮 AI 回复失败，原消息已保留。")
                                .foregroundStyle(palette.error.color)
                        }
                        // 「显示回复翻译」开启时的译文占位区：后端无独立译文字段，绝不编造译文（未验收）。
                        if model.replyPreferences.showReplyTranslation && !turn.reply.isEmpty {
                            Text("当前服务暂未返回独立译文（未验收）")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                .foregroundStyle(palette.textSecondary.color)
                                .padding(.top, 2)
                        }
                        if isReading {
                            // 朗读状态放在对应回复气泡内，避免页面底部输入区因状态按钮额外增高。
                            Label("正在朗读", systemImage: "waveform")
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                .foregroundStyle(palette.accentText.color)
                        }
                        if !model.isSending && (turn.status == .failed || turn.status == .pending) {
                            Button(turn.idempotencyKey != nil ? "确认原发送结果" : "检查并重试") {
                                Task { await model.retry(id: turn.id) }
                            }
                            .disabled(!model.canRetry(turn))
                            .accessibilityIdentifier("chat.retry.\(turn.id)")
                        }
                        if turn.reply.isEmpty {
                            // DTO 只有轮次创建时间；两侧共用原始时间，不虚构 AI 完成时间。
                            ChatInlineTimestampText(text: "", timestamp: turn.createdAt, timeColor: palette.textSecondary.color)
                        }

                        replyActions

                        // 表达建议展开区（对应原型 `.coach`）：留在 AI 气泡内部底部，顶部用 1pt 分隔线划分。
                        if !turn.suggestions.isEmpty && turn.showsSuggestions {
                            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                                Rectangle()
                                    .fill(palette.border.color)
                                    .frame(height: 1)
                                    .padding(.top, 7)

                                ChatSuggestionContent(suggestions: turn.suggestions)
                                    .padding(.top, 4)

                                if turn.audioID != nil {
                                    Text("AI 根据语音及对话生成的建议，仅供参考。")
                                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                        .foregroundStyle(palette.textSecondary.color)
                                }

                                // 底部「填入输入框 →」占位按钮（后端无独立示范句字段，仅做原型位置，未验收）。
                                Button(action: onFillSuggestionUnavailable) {
                                    HStack(spacing: 4) {
                                        Text("填入输入框")
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 13, weight: .semibold))
                                    }
                                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                                    .foregroundStyle(palette.accentText.color)
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("填入输入框（当前服务暂未提供独立示范句）")
                                .accessibilityIdentifier("chat.suggestions.fill.\(turn.id)")
                            }
                        }
                    }
                    .foregroundStyle(palette.textPrimary.color)
                    .padding(.horizontal, ChatCompactLayout.bubbleHorizontalPadding)
                    .padding(.vertical, ChatCompactLayout.bubbleVerticalPadding)
                    .background {
                        let position = assistantPosition
                        // 建议来源消失时直接更换画笔，后续流式更新不延续旧的开合形变。
                        let canMorph = allowsBubbleMotion && !turn.suggestions.isEmpty
                        ChatBubblePaint(shape: ChatBubbleShape(
                            isUser: false, position: position, direction: layoutDirection, progress: suggestionsProgress
                        ), allowsMotion: canMorph)
                        .id(ChatBubblePaintIdentity(epoch: paintEpoch, rightToLeft: layoutDirection == .rightToLeft,
                                                    position: position, isStatic: !canMorph))
                        .transition(.identity)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("AI 消息")
            }
        }
    }

    /// AI 回复操作行（对应原型 `.actions`）：
    /// 左侧为 44×44 的「朗读」与「复制」图标，有建议时最右推齐「✦ 表达建议 ▾ / ×」链接按钮。
    private var replyActions: some View {
        HStack(spacing: 2) {
            if turn.status == .done || turn.status == .streaming {
                Button { model.toggleReading(id: turn.id, lookAhead: lookAhead) } label: {
                    Image(systemName: isReading ? "stop.fill" : "speaker.wave.2")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!model.reading.canRead || turn.reply.isEmpty)
                .accessibilityLabel(isReading ? "停止朗读" : "朗读回复")
                .accessibilityIdentifier("chat.read.\(turn.id)")
            }
            if !turn.reply.isEmpty {
                Button {
                    UIPasteboard.general.string = turn.reply
                    copied = true
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(copied ? "已复制回复" : "复制回复")
                .accessibilityIdentifier("chat.copy.\(turn.id)")
                .task(id: copied) {
                    guard copied else { return }
                    // 给复制成功留一个短暂反馈；视图离开时任务自动取消，不回写旧轮次。
                    do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
                    copied = false
                }
            }
            if !turn.suggestions.isEmpty {
                // 仅在存在表达建议时插入弹性间距把按钮推到最右，避免无建议的短回复被强行撑宽。
                Spacer(minLength: 8)
                Button {
                    guard let expanded = model.toggleSuggestions(id: turn.id) else { return }
                    if expanded { onExpandSuggestions(turn.id) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .semibold))
                        Text("表达建议")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                        Image(systemName: turn.showsSuggestions ? "xmark" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(palette.accentText.color)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(turn.showsSuggestions ? "收起表达建议" : "展开表达建议")
                .accessibilityValue(turn.showsSuggestions ? "已展开" : "已收起")
                .accessibilityIdentifier("chat.suggestions.\(turn.id)")
            }
        }
        .foregroundStyle(palette.textSecondary.color)
        .buttonStyle(.plain)
        // 对齐原型 `margin: 2px -5px -8px`：在保留 44pt 触摸高度的同时让操作行视觉贴合气泡底部。
        .padding(.top, 2)
        .padding(.horizontal, -5)
        .padding(.bottom, -8)
    }
}

/// 用户气泡从轮次读取正文与发送状态；发音建议仍只在 AI 回复的建议区展示。
/// 用户气泡右对齐、最大宽 80%、内边距 15×13；短尾随布局方向镜像，图片保持 80×80 自动换行。
@MainActor
private struct ChatUserBubble: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let turn: ChatTurnState
    let position: ChatBubblePosition
    let direction: LayoutDirection
    let insertion: ChatBubbleInsertion?
    let paintEpoch: UUID
    let viewportSize: CGSize
    let resolveInsertion: (String, Bool) -> Void
    private var message: ChatUserMessage { turn.userMessage }
    private var bubbleForeground: Color {
        failed ? palette.textPrimary.color : ChatBubbleSurface.outgoingForeground(palette: palette).color
    }
    private var failed: Bool { turn.status == .failed || (turn.isTranscribing && model.voice.phase == .failed) }
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService
    let editResend: () -> Void

    var body: some View {
        ChatTrailingBubbleLayout {
            VStack(alignment: .leading, spacing: 8) {
                if !message.images.isEmpty {
                    // 服务端返回多少张就展示多少张；5 张限制只用于新发送，不裁剪旧历史。
                    // 使用自动换行流式布局排布 80×80 方格缩略图，1 张图时不会把短气泡撑满 80%。
                    ChatPhotoWrapLayout(spacing: ChatCompactLayout.photoGridSpacing) {
                        ForEach(message.images) { image in
                            ChatHistoryImageView(
                                image: image,
                                service: service,
                                localData: message.localImageData[image.id],
                                thumbnailSize: ChatCompactLayout.photoThumbSize
                            )
                        }
                    }
                }
                if turn.isTranscribing {
                    HStack(spacing: 8) {
                        Button { model.toggleLocalRecording(id: turn.id) } label: {
                            Image(systemName: model.selectedAudioId == turn.id && model.audio.isPlaying ? "pause.fill" : "waveform")
                                .font(.system(size: 14)).frame(width: 42, height: 28)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.selectedAudioId == turn.id && model.isLoadingAudio)
                        .accessibilityLabel("播放或暂停本机录音")
                        Text("\((turn.recording?.durationMs ?? 0) / 1_000)″").font(.system(size: 11))
                        Image(systemName: "square.and.pencil").font(.system(size: 12))
                            .foregroundStyle(bubbleForeground)
                            .accessibilityLabel("转写完成后可编辑")
                    }
                    if !failed { Text("正在转写…").font(.system(size: 14)) }
                    if model.selectedAudioId == turn.id, let error = model.audioErrorMessage {
                        Text(error).font(.system(size: 12))
                    }
                } else if let audioId = message.audioId {
                    HStack(spacing: 8) {
                        ChatHistoryAudioButton(audioId: audioId, model: model, foreground: bubbleForeground)
                        // 图标只回填草稿；用户确认发送后才新增轮次，不修改原历史。
                        Button(action: editResend) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 12))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.canEditResend)
                        .accessibilityLabel("编辑文字重发")
                        .accessibilityIdentifier("chat.editResend.\(audioId)")
                    }
                }
                if !turn.isTranscribing {
                    ChatInlineTimestampText(text: message.text, timestamp: message.createdAt,
                                            color: bubbleForeground, timeColor: bubbleForeground)
                }
                if failed {
                    // 失败属于原消息，提示与操作留在气泡内，绝不改变输入栏高度。
                    Text("⚠ 发送失败").font(.system(size: 13, weight: .semibold))
                    if turn.recording != nil {
                        Text("网络连接中断，录音已保留在本机").font(.system(size: 12))
                    }
                    if let detail = turn.isTranscribing ? model.voice.message : turn.failureMessage {
                        Text(detail).font(.system(size: 12))
                    }
                    HStack(spacing: 8) {
                        Button("重新发送") { Task { await model.retry(id: turn.id) } }
                            .disabled(turn.isTranscribing ? !model.voice.canRetry : !model.canRetry(turn))
                        Button("丢弃") { model.discardFailedVoice(id: turn.id) }
                            .disabled(model.isSending)
                    }
                    .font(.system(size: 12))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }
            }
            // Speaker 的蓝色消息面与白色前景映射到发送方；失败态切换为浅红提示底和深色前景。
            .foregroundStyle(bubbleForeground)
            .tint(failed ? palette.error.color : bubbleForeground)
            .progressViewStyle(AppProgressViewStyle(tint: failed ? palette.error.color : bubbleForeground))
            .padding(.horizontal, ChatCompactLayout.bubbleHorizontalPadding)
            .padding(.vertical, ChatCompactLayout.bubbleVerticalPadding)
            .background {
                // 失效或离屏的提示不留给下一次布局。释出的画笔保留身份，让弹簧从当前轮廓收尾。
                let offer = insertion.flatMap { candidate -> ChatBubbleInsertion? in
                    guard !failed, candidate.released || ContinuousClock.now < candidate.expiresAt else { return nil }
                    return candidate
                }
                let waiting = offer?.released == false
                ChatBubblePaint(shape: ChatBubbleShape(isUser: true, position: position, direction: direction,
                                                      progress: waiting ? 0 : 1),
                                allowsMotion: offer != nil, failed: failed)
                    .id(ChatBubblePaintIdentity(epoch: paintEpoch, rightToLeft: direction == .rightToLeft,
                                                position: position, insertionID: offer?.turnID, failed: failed))
                    .transition(.identity)
                    .overlay {
                        if let offer, waiting {
                            // 新发信号已指定轮次，不能用历史行的 onAppear 判断它是不是新消息。
                            // iOS 16 用覆盖层读取气泡的实际位置，不改变正文布局，也不持续观察滚动。
                            GeometryReader { geometry in
                                Color.clear.onAppear {
                                    let frame = geometry.frame(in: .named(ChatBubbleInsertion.viewport))
                                    let viewport = CGRect(origin: .zero, size: viewportSize)
                                    // 首次布局后由页面复核身份和时限。离屏或过期就撤掉提示，
                                    // 否则只释放画笔的动画；两种结果都会移除这个测量层。
                                    resolveInsertion(offer.turnID, !frame.intersection(viewport).isEmpty)
                                }
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("用户消息")
    }
}

private struct ChatSuggestionContent: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let suggestions: ChatSuggestions

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            if let language = suggestions.language {
                Text("语言建议")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.accentText.color)
                Text(language)
            }
            if let pronunciation = suggestions.pronunciation {
                Text("发音建议")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.accentText.color)
                Text(pronunciation)
            }
            if !suggestions.issues.isEmpty {
                Text("逐词建议")
                    .fontWeight(.semibold)
                    .foregroundStyle(palette.accentText.color)
                // 相同单词可以有多条问题，用数组位置标识静态条目，不能把单词当作唯一 ID。
                ForEach(Array(suggestions.issues.enumerated()), id: \.offset) { item in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(item.element.word).fontWeight(.semibold)
                        Text(item.element.issue)
                            .foregroundStyle(palette.textSecondary.color)
                    }
                }
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .foregroundStyle(palette.textPrimary.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

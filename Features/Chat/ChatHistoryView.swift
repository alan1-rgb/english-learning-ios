import SwiftUI
import UIKit

@MainActor
struct ChatHistoryView: View {
    @StateObject private var model: ChatHistoryModel
    @StateObject private var camera = ChatCameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var session: AuthSession
    // UIKit 输入框通过 Binding 双向同步焦点，编辑重发可直接调起键盘。
    @State private var inputFocused = false
    @State private var pasteTask: Task<Void, Never>?
    @State private var pendingResendID: String?
    @State private var showsImageMenu = false
    @State private var showsScenarioDetails = false
    @State private var dismissedNotice: String?
    @Environment(\.dismiss) private var dismiss
    // 导航栈可能保留已离开的视图；前台通知只能恢复当前可见会话，不能复活旧订阅。
    @State private var isVisible = false
    private let service: ChatService
    private let switchScenario: () -> Void
    private let newConversation: () -> Void
    private let showHistory: () -> Void

    init(model: ChatHistoryModel, service: ChatService, switchScenario: @escaping () -> Void,
         newConversation: @escaping () -> Void, showHistory: @escaping () -> Void) {
        self.service = service
        self.switchScenario = switchScenario
        self.newConversation = newConversation
        self.showHistory = showHistory
        _model = StateObject(wrappedValue: model)
    }

    // 滚动定位仍只作用于历史消息；输入栏不放进 ScrollView，避免随消息一起滚走。
    private var historyContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    if model.conversation != nil {
                        if model.turns.isEmpty {
                            Text("对话已创建，发送一句话开始交流。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, Tokens.Spacing.xl)
                        }
                        LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                            ForEach(model.turns) { turn in
                                ChatTurnView(turn: turn, model: model, service: service,
                                             lookAhead: session.readingPreferences.lookAhead,
                                             editResend: { requestResend(turn.id) })
                                    .id(turn.id)
                            }
                        }
                    }
                    // 选择器宿主常驻，消息本身仍惰性加载；滚动历史不会卸载正在显示的相册或相机。
                    ChatImageInputView(model: model, camera: camera, service: service, showsSourceMenu: $showsImageMenu)
                    if model.resendDraft != nil {
                        HStack {
                            Text("编辑文字重发 · 保留原录音")
                            Button("移除录音") { model.removeResendAudio() }.disabled(model.isSending)
                        }
                        .speakerCard()
                    }
                    if let message = model.errorMessage {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(message)
                            Button("重试加载历史") { Task { await model.load() } }
                                .disabled(model.isLoading)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // 提示卡与场景说明共用普通卡片容器；聊天消息气泡仍采用独立的 bubble 圆角。
                        .speakerCard()
                    } else if model.conversation == nil || model.isLoading {
                        ProgressView("正在读取对话历史…")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, Tokens.Spacing.xl)
                    }
                }
                .padding(Tokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .refreshable { await model.load() }
            // 新轮次定位到最新气泡；流式正文变化也跟随底部，避免输入框遮住刚收到的内容。
            .onChange(of: model.turns.last?.id) { id in
                if let id = id { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onChange(of: model.turns.last?.reply) { _ in
                if model.isSending, let id = model.turns.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    var body: some View {
        // 根层通过 VStack 为胶囊 TabBar 实际留位，软件键盘出现时隐藏底栏并释放占位。
        // 本页的 VStack 按输入栏实际高度缩短历史滚动区，
        // 配合消息列表原有的 padding，让最后一条消息也能完整滚到输入栏上方。
        // 不忽略键盘安全区、不写死底部高度：键盘弹出或输入框增高时由 SwiftUI 重新布局。
        VStack(spacing: 0) {
            compactToolbar
            historyContent
            composer
        }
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
                .padding(.top, 44)
            }
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        // 自定义横向栏已经包含返回按钮；隐藏系统栏，避免额外占用一整行高度。
        .toolbar(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsScenarioDetails) {
            if let conversation = model.conversation {
                NavigationStack {
                    ScrollView { scenarioHeader(conversation).padding() }
                        .background(Tokens.Colors.background)
                        .navigationTitle(conversation.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { showsScenarioDetails = false } }
                }
                .presentationDetents([.medium, .large])
            }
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
        .onDisappear {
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

    private var compactToolbar: some View {
        ChatCompactToolbar {
            Button { dismiss() } label: { Label("返回", systemImage: "chevron.left") }
                .frame(minHeight: 44)
                .accessibilityIdentifier("chat.back")
            Menu {
                Button("选择场景", action: switchScenario)
                    .disabled(model.conversation == nil || !model.canEditResend || camera.isRequestingPermission)
                Button("当前场景与目标") { showsScenarioDetails = true }
                    .disabled(model.conversation == nil)
            } label: {
                HStack(spacing: 4) { Text("场景选择"); Image(systemName: "chevron.down").font(.system(size: 9)) }
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("chat.switchScenario")
            Menu {
                Picker("回复语言", selection: Binding(
                    get: { model.replyPreferences.language }, set: { model.replyPreferences.language = $0 }
                )) {
                    ForEach(ChatReplyLanguage.allCases) { language in Text(language.title).tag(language) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(model.replyPreferences.language.title)
                    Image(systemName: "chevron.down").font(.system(size: 9))
                }
                .frame(minHeight: 44)
            }
            .accessibilityLabel("回复语言：\(model.replyPreferences.language.title)")
            .accessibilityIdentifier("chat.replyLanguage")
            // 顶栏开关直接持久化自动朗读偏好，发送时模型据此创建本轮队列。
            Toggle(isOn: Binding(
                get: { model.replyPreferences.autoReadReplies },
                set: { model.replyPreferences.autoReadReplies = $0 }
            )) {
                Label("自动朗读回复", systemImage: "speaker.wave.2")
            }
            .toggleStyle(.button)
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("chat.autoReadReplies")
            Button(action: newConversation) { Label("新会话", systemImage: "plus") }
                .frame(minHeight: 44)
                .disabled(!model.canEditResend || camera.isRequestingPermission)
                .accessibilityIdentifier("chat.newConversation")
            Button("历史", action: showHistory)
                .frame(minHeight: 44)
                .accessibilityIdentifier("chat.history")
            NavigationLink {
                SpeakingTasksView(service: SpeakingTasksService(client: service.client))
                    .toolbar(.visible, for: .navigationBar)
            } label: { Text("口语任务").frame(minHeight: 44) }
                .accessibilityIdentifier("chat.speakingTasks")
        }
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

    private var composer: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            HStack(alignment: .bottom, spacing: 2) {
                Button { model.voice.usesVoice.toggle() } label: {
                    Image(systemName: model.voice.usesVoice ? "keyboard" : "mic.fill")
                        .font(.system(size: 20)).frame(width: 44, height: 45)
                }
                .disabled(model.voice.isBusy || model.voice.file != nil || !model.images.items.isEmpty
                          || model.images.isBusy || camera.isRequestingPermission || model.resendDraft != nil)
                .accessibilityLabel(model.voice.usesVoice ? "切换键盘输入" : "切换语音输入")
                .accessibilityIdentifier("chat.inputMode")
                if model.voice.usesVoice {
                    ChatVoiceInputView(model: model.voice)
                } else {
                    ChatComposerTextView(text: $model.draft, isFocused: $inputFocused,
                                         onPasteImages: pasteImages)
                        // 保留原生多行编辑、中文组词和图片粘贴，仅替换外层容器为胶囊。
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: ChatCompactLayout.composerHeight)
                        .background(Tokens.Colors.card,
                                    in: RoundedRectangle(cornerRadius: ChatCompactLayout.composerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: ChatCompactLayout.composerRadius)
                                .strokeBorder(Tokens.Colors.border, lineWidth: 1)
                        }
                }
                    Button { inputFocused = false; model.voice.usesVoice = false; showsImageMenu = true } label: {
                        Image(systemName: "photo").font(.system(size: 19)).frame(width: 44, height: 45)
                    }
                    .disabled(model.voice.isBusy || model.images.isBusy || camera.isRequestingPermission)
                    .accessibilityLabel("添加图片")
                    .accessibilityIdentifier("chat.images.add")
                    Button { Task { await model.send() } } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(model.canSend ? Tokens.Colors.onPrimary : Tokens.Colors.textSecondary)
                            .frame(width: 36, height: 36)
                            .background(model.canSend ? Tokens.Colors.primary : Tokens.Colors.card, in: Circle())
                            .frame(width: 44, height: 45)
                            .contentShape(Rectangle())
                    }
                    .disabled(!model.canSend || camera.isRequestingPermission)
                    .accessibilityLabel("发送消息")
                    .accessibilityIdentifier("chat.send")
            }
            .buttonStyle(.plain)
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .padding(Tokens.Spacing.sm)
        .background(Tokens.Colors.background)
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

    private func scenarioHeader(_ conversation: ChatConversationDetail) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(conversation.scenario)
            Text("目标：\(conversation.goal)")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        }
        .foregroundStyle(Tokens.Colors.textSecondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }
}

@MainActor
private struct ChatTurnView: View {
    let turn: ChatTurnState
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService
    let lookAhead: Bool
    let editResend: () -> Void
    @State private var copied = false

    private var isReading: Bool { model.reading.turnID == turn.id && model.reading.isReading }

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            if !turn.hidesUserMessage || turn.status == .failed {
                ChatUserBubble(turn: turn, model: model, service: service, editResend: editResend)
            }
            if !turn.isTranscribing && turn.status != .failed {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    // AI 回复直接排在页面背景上；辅助操作位于正文下方，不再重复显示身份徽标。
                    if turn.hidesUserMessage {
                        Text("历史中已有相同内容的新消息，原发送结果仍待确认。")
                            .foregroundStyle(Tokens.Colors.textPrimary)
                    }
                    if turn.status == .pending && model.isSending {
                        ChatWaitingView()
                    } else if !turn.reply.isEmpty {
                        ChatInlineTimestampText(text: turn.reply, timestamp: turn.createdAt)
                    } else if turn.status == .pending {
                        Text("AI 回复处理中，下拉刷新可查看最新状态。")
                    } else if turn.status == .done {
                        // 兼容已有空回复历史，不能只留下一个没有解释的空白 AI 气泡。
                        Text("暂无 AI 回复。")
                    }
                    if turn.status == .streaming {
                        Text("正在生成…").foregroundStyle(Tokens.Colors.textPrimary)
                    }
                    if turn.status == .failed {
                        Text(turn.failureMessage ?? "此轮 AI 回复失败，原消息已保留。")
                            .foregroundStyle(Tokens.Colors.textPrimary)
                    }
                    if model.reading.turnID == turn.id && model.reading.isReading {
                        // 朗读状态放在对应回复气泡内，避免页面底部输入区因状态按钮额外增高。
                        Label("正在朗读", systemImage: "waveform")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                            .foregroundStyle(Tokens.Colors.textSecondary)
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
                        ChatInlineTimestampText(text: "", timestamp: turn.createdAt)
                    }
                    replyActions
                    if !turn.suggestions.isEmpty && turn.showsSuggestions {
                        ChatSuggestionContent(suggestions: turn.suggestions)
                            .padding(.top, 4)
                        if turn.audioID != nil {
                            Text("AI 根据语音及对话生成的建议，仅供参考。")
                                .font(.system(size: 11))
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        }
                    }
                }
                .foregroundStyle(Tokens.Colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("AI 消息")
            }
        }
    }

    private var replyActions: some View {
        HStack(spacing: 0) {
            if turn.status == .done || turn.status == .streaming {
                Button { model.toggleReading(id: turn.id, lookAhead: lookAhead) } label: {
                    Image(systemName: isReading ? "stop.fill" : "speaker.wave.2")
                        .frame(width: 44, height: 36)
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
                        .frame(width: 44, height: 36)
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
                Button { model.toggleSuggestions(id: turn.id) } label: {
                    Circle().fill(turn.showsSuggestions ? Tokens.Colors.primary : Tokens.Colors.textSecondary)
                        .frame(width: 7, height: 7)
                        .frame(width: 44, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(turn.showsSuggestions ? "收起表达建议" : "展开表达建议")
                .accessibilityValue(turn.showsSuggestions ? "已展开" : "已收起")
                .accessibilityIdentifier("chat.suggestions.\(turn.id)")
            }
        }
        .font(.system(size: 14))
        .foregroundStyle(Tokens.Colors.textSecondary)
        .buttonStyle(.plain)
    }
}

/// 用户气泡从轮次读取正文与发送状态；发音建议仍只在 AI 回复的建议区展示。
@MainActor
private struct ChatUserBubble: View {
    let turn: ChatTurnState
    private var message: ChatUserMessage { turn.userMessage }
    private var failed: Bool { turn.status == .failed || (turn.isTranscribing && model.voice.phase == .failed) }
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService
    let editResend: () -> Void

    var body: some View {
        ChatTrailingBubbleLayout {
            VStack(alignment: .leading, spacing: 4) {
                if !message.images.isEmpty {
                    // 服务端返回多少张就展示多少张；5 张限制只用于新发送，不裁剪旧历史。
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Tokens.Spacing.xs),
                                             count: message.images.count == 1 ? 1 : 2),
                              spacing: Tokens.Spacing.xs) {
                        ForEach(message.images) { image in
                            ChatHistoryImageView(image: image, service: service,
                                                 localData: message.localImageData[image.id])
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
                            .foregroundStyle(Tokens.Colors.textSecondary)
                            .accessibilityLabel("转写完成后可编辑")
                    }
                    if !failed { Text("正在转写…").font(.system(size: 14)) }
                    if model.selectedAudioId == turn.id, let error = model.audioErrorMessage {
                        Text(error).font(.system(size: 12))
                    }
                } else if let audioId = message.audioId {
                    HStack(spacing: 8) {
                        ChatHistoryAudioButton(audioId: audioId, model: model,
                                               foreground: failed ? Tokens.Colors.textPrimary : Tokens.Colors.onPrimary)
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
                                            color: failed ? Tokens.Colors.textPrimary : Tokens.Colors.onPrimary)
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
            // Speaker Player 的蓝色消息面与白色前景映射到发送方；不再用透明度混出新底色。
            // 图片/音频加载圈和操作按钮也切成 onPrimary，避免蓝色控件消失在蓝底上。
            .foregroundStyle(failed ? Tokens.Colors.textPrimary : Tokens.Colors.onPrimary)
            .tint(failed ? Tokens.Colors.error : Tokens.Colors.onPrimary)
            .progressViewStyle(AppProgressViewStyle(tint: failed ? Tokens.Colors.error : Tokens.Colors.onPrimary))
            .padding(.horizontal, ChatCompactLayout.bubbleHorizontalPadding)
            .padding(.vertical, ChatCompactLayout.bubbleVerticalPadding)
            .background(failed ? Tokens.Colors.error.opacity(0.10) : Tokens.Colors.primary,
                        in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                if failed { RoundedRectangle(cornerRadius: 18).strokeBorder(Tokens.Colors.error.opacity(0.35), lineWidth: 1) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("用户消息")
    }
}

private struct ChatSuggestionContent: View {
    let suggestions: ChatSuggestions

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            if let language = suggestions.language {
                Text("语言建议").fontWeight(.semibold)
                Text(language)
            }
            if let pronunciation = suggestions.pronunciation {
                Text("发音建议").fontWeight(.semibold)
                Text(pronunciation)
            }
            if !suggestions.issues.isEmpty {
                Text("逐词建议").fontWeight(.semibold)
                // 相同单词可以有多条问题，用数组位置标识静态条目，不能把单词当作唯一 ID。
                ForEach(Array(suggestions.issues.enumerated()), id: \.offset) { item in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(item.element.word).fontWeight(.semibold)
                        Text(item.element.issue)
                    }
                }
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

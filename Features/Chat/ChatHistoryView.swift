import SwiftUI

@MainActor
struct ChatHistoryView: View {
    @StateObject private var model: ChatHistoryModel
    @StateObject private var camera = ChatCameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var session: AuthSession
    @FocusState private var inputFocused: Bool
    // 导航栈可能保留已离开的视图；前台通知只能恢复当前可见会话，不能复活旧订阅。
    @State private var isVisible = false
    private let service: ChatService

    init(model: ChatHistoryModel, service: ChatService) {
        self.service = service
        _model = StateObject(wrappedValue: model)
    }

    // 滚动定位仍只作用于历史消息；输入栏不放进 ScrollView，避免随消息一起滚走。
    private var historyContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    if let conversation = model.conversation {
                        scenarioHeader(conversation)
                        if model.turns.isEmpty {
                            Text("对话已创建，发送一句话开始交流。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, Tokens.Spacing.xl)
                        }
                        ForEach(model.turns) { turn in
                            ChatTurnView(turn: turn, model: model, service: service,
                                         lookAhead: session.readingPreferences.lookAhead)
                                .id(turn.id)
                        }
                    }
                    if let message = model.errorMessage {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(message)
                            Button("重试加载历史") { Task { await model.load() } }
                                .disabled(model.isLoading)
                        }
                        .padding(Tokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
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
        // 根视图的 safeAreaInset 已为胶囊 TabBar 留位；输入栏改为普通底部视图，
        // 不再与根层嵌套插入同一底部安全区。VStack 按输入栏实际高度缩短历史滚动区，
        // 配合消息列表原有的 padding，让最后一条消息也能完整滚到输入栏上方。
        // 不忽略键盘安全区、不写死底部高度：键盘弹出或输入框增高时由 SwiftUI 重新布局。
        VStack(spacing: 0) {
            historyContent
            composer
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle(model.conversation?.title ?? "对话历史")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // 已取消的出现任务不能重新把离页视图标记为可见。
            guard !Task.isCancelled else { return }
            isVisible = true
            if scenePhase == .active { await model.activate() }
        }
        .onDisappear {
            // 相机是本页主动展示的全屏界面，不把这次遮挡当作退出会话。
            if !camera.showsCamera {
                isVisible = false
                camera.suspend()
                model.deactivate()
            }
        }
        .onChange(of: scenePhase) { phase in
            guard isVisible else { return }
            // 权限弹窗本身会短暂 inactive；手指松开仍由触摸控件取消，不能把弹窗误当成离页。
            if phase == .background {
                camera.suspend()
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
        .onChange(of: model.voice.usesVoice) { usesVoice in inputFocused = !usesVoice }
    }

    private var capabilitiesUnavailable: Bool {
        model.capabilities?.configured != true || model.capabilities?.transcriptionAvailable != true
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            // 同步失败不遮住已读历史，重连提示与发送失败分别展示，避免误导用户重复发送。
            if let notice = model.syncNotice {
                Text(notice).foregroundStyle(Tokens.Colors.textSecondary)
            }
            if let message = model.capabilityMessage {
                ChatCapabilityNotice(message: message, isChecking: model.isCheckingCapabilities) {
                    Task { await model.refreshCapabilities() }
                }
            }
            if let notice = model.reading.notice {
                HStack {
                    Text(notice)
                    Button("检查朗读") { Task { await model.reading.refreshCapability() } }
                        .disabled(model.reading.isChecking)
                }
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
            }
            if model.reading.isReading {
                Button { model.reading.stop() } label: {
                    Label("停止朗读", systemImage: "stop.fill")
                }
            }
            if !model.voice.usesVoice {
                ChatImageInputView(model: model, camera: camera)
            }
            HStack(alignment: .bottom, spacing: Tokens.Spacing.sm) {
                Button { model.voice.usesVoice.toggle() } label: {
                    Image(systemName: model.voice.usesVoice ? "keyboard" : "mic.fill")
                        .font(.title3).frame(minWidth: 44, minHeight: 44)
                }
                .disabled(model.voice.isBusy || model.voice.file != nil || !model.images.items.isEmpty
                          || model.images.isBusy || camera.isRequestingPermission)
                .accessibilityLabel(model.voice.usesVoice ? "切换键盘输入" : "切换语音输入")
                .accessibilityIdentifier("chat.inputMode")
                if model.voice.usesVoice {
                    ChatVoiceInputView(model: model.voice)
                } else {
                    TextField("输入英文消息", text: $model.draft, axis: .vertical)
                        .focused($inputFocused)
                        .lineLimit(1...5)
                        .padding(Tokens.Spacing.sm)
                        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.bubble))
                        .accessibilityIdentifier("chat.input")
                    Button { Task { await model.send() } } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 32))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .disabled(!model.canSend || camera.isRequestingPermission)
                    .accessibilityLabel("发送消息")
                    .accessibilityIdentifier("chat.send")
                }
            }
            if model.voice.usesVoice, capabilitiesUnavailable {
                Text("语音输入暂不可用，请重新检查服务；仍可使用键盘输入。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
                Button("检查语音服务") { Task { await model.refreshCapabilities() } }
                    .disabled(model.isCheckingCapabilities)
            }
            if !model.voice.usesVoice, let message = model.voice.message {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
            }
            if model.draft.utf16.count > model.maxTextLength {
                Text("消息过长，请缩短后发送（上限 \(model.maxTextLength) 字符，表情可能占多个字符）。")
                    .foregroundStyle(.red)
            }
            if !model.isSending, let last = model.turns.last, last.status == .pending {
                Text("上一轮仍在处理中。可下拉刷新，或点击该轮的「检查并重试」。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .padding(Tokens.Spacing.sm)
        .background(Tokens.Colors.background)
    }

    private func scenarioHeader(_ conversation: ChatConversationDetail) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(conversation.scenario)
            Text("目标：\(conversation.goal)")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        }
        .foregroundStyle(Tokens.Colors.textSecondary)
        .padding(Tokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }
}

@MainActor
private struct ChatTurnView: View {
    let turn: ChatTurnState
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService
    let lookAhead: Bool
    // 折叠状态保存在轮次模型，增量和最终快照更新不会让建议自行展开。
    private var showsSuggestions: Binding<Bool> {
        Binding(get: { turn.showsSuggestions }, set: { _ in model.toggleSuggestions(id: turn.id) })
    }

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            if !turn.hidesUserMessage {
                ChatUserBubble(message: turn.userMessage, model: model, service: service)
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    // 紧凑身份标签使用共享 Badge 形态；正文和建议仍保留原来的展示顺序。
                    AppTag(title: "AI", systemImage: "sparkles", appearance: .filled)
                    if turn.hidesUserMessage {
                        Text("历史中已有相同内容的新消息，原发送结果仍待确认。")
                            .foregroundStyle(Tokens.Colors.textPrimary)
                    }
                    if turn.status == .pending && model.isSending {
                        ChatWaitingView()
                    } else if !turn.reply.isEmpty {
                        Text(turn.reply).textSelection(.enabled)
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
                    if !model.isSending && (turn.status == .failed || turn.status == .pending) {
                        Button(turn.idempotencyKey != nil ? "确认原发送结果" : "检查并重试") {
                            Task { await model.retry(id: turn.id) }
                        }
                        .disabled(!model.canRetry(turn))
                        .accessibilityIdentifier("chat.retry.\(turn.id)")
                    }
                    if turn.status == .done || turn.status == .streaming {
                        Button {
                            model.toggleReading(id: turn.id, lookAhead: lookAhead)
                        } label: {
                            Label(model.reading.turnID == turn.id && model.reading.isReading ? "停止朗读" : "朗读回复",
                                  systemImage: model.reading.turnID == turn.id && model.reading.isReading ? "stop.fill" : "speaker.wave.2")
                        }
                        .disabled(!model.reading.configured || model.reading.isChecking || turn.reply.isEmpty)
                    }
                    if !turn.suggestions.isEmpty {
                        DisclosureGroup(isExpanded: showsSuggestions) {
                            ChatSuggestionContent(suggestions: turn.suggestions)
                                .padding(.top, Tokens.Spacing.xs)
                            if turn.audioID != nil {
                                // 服务端未提供具体提供商字段，只声明建议的 AI 属性，不猜测回落路径。
                                Text("AI 根据语音及对话生成的建议，仅供参考。")
                                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                    .foregroundStyle(Tokens.Colors.textPrimary)
                            }
                        } label: {
                            Text("表达建议")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                        }
                        .accessibilityIdentifier("chat.suggestions.\(turn.id)")
                    }
                    // DTO 只有轮次创建时间，没有独立回复时间；两侧使用同一个原始时间，不虚构完成时间。
                    ChatBubbleTimestamp(value: turn.createdAt)
                }
                // Speaker 灰色 Surface 对应 AI 内容，圆角继续使用既有 bubble=18。
                // 辅助内容与正文均使用可读的 Speaker 主文字色，不沿用旧主题的三级文字色。
                .foregroundStyle(Tokens.Colors.textPrimary)
                .padding(Tokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.bubble))
                Spacer(minLength: Tokens.Spacing.xxl)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("AI 消息")
        }
    }
}

/// 这个视图只接收用户展示模型，结构上不可能把 pronunciationFeedback 放进用户气泡。
@MainActor
private struct ChatUserBubble: View {
    let message: ChatUserMessage
    @ObservedObject var model: ChatHistoryModel
    let service: ChatService

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Spacer(minLength: Tokens.Spacing.xxl)
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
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
                if let audioId = message.audioId {
                    ChatHistoryAudioButton(audioId: audioId, model: model)
                }
                if !message.text.isEmpty {
                    if message.audioId != nil {
                        Text("语音转写")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                            .foregroundStyle(Tokens.Colors.onPrimary)
                    }
                    Text(message.text).textSelection(.enabled)
                }
                ChatBubbleTimestamp(value: message.createdAt, color: Tokens.Colors.onPrimary)
            }
            // Speaker Player 的蓝色消息面与白色前景映射到发送方；不再用透明度混出新底色。
            // 图片/音频加载圈和操作按钮也切成 onPrimary，避免蓝色控件消失在蓝底上。
            .foregroundStyle(Tokens.Colors.onPrimary)
            .tint(Tokens.Colors.onPrimary)
            .progressViewStyle(AppProgressViewStyle(tint: Tokens.Colors.onPrimary))
            .padding(Tokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tokens.Colors.primary,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.bubble))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("用户消息")
    }
}

/// 时间属于气泡内部的次要内容；不再单独占据两条消息之间的时间分隔行。
private struct ChatBubbleTimestamp: View {
    let value: String
    // 两侧背景不同，由发送方传入白色；AI 默认主文字色，避免旧三级文字色混入 Speaker 配色。
    var color: Color = Tokens.Colors.textPrimary

    var body: some View {
        Text(ChatTimestamp.text(value))
            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .trailing)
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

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
    // 导航栈可能保留已离开的视图；前台通知只能恢复当前可见会话，不能复活旧订阅。
    @State private var isVisible = false
    private let service: ChatService
    private let switchScenario: () -> Void

    init(model: ChatHistoryModel, service: ChatService, switchScenario: @escaping () -> Void) {
        self.service = service
        self.switchScenario = switchScenario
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
                                         lookAhead: session.readingPreferences.lookAhead,
                                         editResend: { requestResend(turn.id) })
                                .id(turn.id)
                        }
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
            historyContent
            composer
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle(model.conversation?.title ?? "对话历史")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(action: switchScenario) {
                    Label("切换场景", systemImage: "rectangle.2.swap")
                }
                .disabled(model.conversation == nil || !model.canEditResend || camera.isRequestingPermission)
                .accessibilityIdentifier("chat.switchScenario")
                // 开关始终可操作，正在生成或朗读时也能立即关闭；偏好由模型持久化。
                Toggle(isOn: Binding(
                    get: { model.replyPreferences.autoReadReplies },
                    set: { model.replyPreferences.autoReadReplies = $0 }
                )) {
                    Label("自动朗读回复", systemImage: "speaker.wave.2")
                }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .accessibilityIdentifier("chat.autoReadReplies")
                Menu {
                    Picker("回复语言", selection: Binding(
                        get: { model.replyPreferences.language },
                        set: { model.replyPreferences.language = $0 }
                    )) {
                        ForEach(ChatReplyLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                } label: {
                    Text(model.replyPreferences.language.title)
                }
                .accessibilityLabel("回复语言：\(model.replyPreferences.language.title)")
                .accessibilityIdentifier("chat.replyLanguage")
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
            // 自动朗读和气泡中的手动朗读共用同一个前瞻偏好，开始一轮后由模型冻结。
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
        .onChange(of: model.voice.usesVoice) { usesVoice in inputFocused = !usesVoice }
        .onChange(of: session.readingPreferences.lookAhead) { lookAhead in
            // 只更新下一轮的输入值，已经创建的朗读队列继续使用自己的快照。
            model.readingLookAhead = lookAhead
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            // 同步失败不遮住已读历史，重连提示与发送失败分别展示，避免误导用户重复发送。
            if let notice = model.syncNotice {
                Text(notice).foregroundStyle(Tokens.Colors.textSecondary)
            }
            // 语音模式在录音按钮下显示同一诊断，避免页面上下重复出现错误和重试按钮。
            if !model.voice.usesVoice, let message = model.capabilityMessage {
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
            if !model.voice.usesVoice {
                ChatImageInputView(model: model, camera: camera, service: service)
                if let restored = model.resendDraft {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        HStack {
                            Label("编辑文字重发 · 保留原录音", systemImage: "waveform")
                            Spacer(minLength: 0)
                            Button("移除录音") { model.removeResendAudio() }
                                .disabled(model.isSending)
                        }
                        Text("修改文字后将发送为新消息，发音点评沿用原录音。")
                        if !restored.suggestions.isEmpty {
                            DisclosureGroup("原录音发音点评") {
                                ChatSuggestionContent(suggestions: restored.suggestions)
                            }
                        }
                    }
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .speakerCard()
                    .accessibilityIdentifier("chat.resendDraft")
                }
            }
            HStack(alignment: .bottom, spacing: Tokens.Spacing.sm) {
                Button { model.voice.usesVoice.toggle() } label: {
                    Image(systemName: model.voice.usesVoice ? "keyboard" : "mic.fill")
                        .font(.title3).frame(minWidth: 44, minHeight: 44)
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
                        // 输入框只负责接收系统粘贴动作，图片仍由相册共用的模型处理和上传。
                        .speakerInputStyle(label: "消息")
                    Button { Task { await model.send() } } label: {
                        Image(systemName: "arrow.up")
                    }
                    // 实心背景由主按钮提供，避免再嵌套圆形实心图标；发送条件与动作保持不变。
                    .buttonStyle(.appPrimary)
                    .disabled(!model.canSend || camera.isRequestingPermission)
                    .accessibilityLabel("发送消息")
                    .accessibilityIdentifier("chat.send")
                }
            }
            // 模型提供具体失败阶段；同一条提示也由 XCTest 验证，视图不再把所有失败压成一句话。
            if model.voice.usesVoice, let message = model.voiceCapabilityMessage {
                Text(message)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                Button("检查语音服务") { Task { await model.refreshCapabilities() } }
                    .disabled(model.isCheckingCapabilities)
            }
            if !model.voice.usesVoice, let message = model.voice.message {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
            }
            if model.draft.utf16.count > model.maxTextLength {
                Text("消息过长，请缩短后发送（上限 \(model.maxTextLength) 字符，表情可能占多个字符）。")
                    .foregroundStyle(Tokens.Colors.error)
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
    // 折叠状态保存在轮次模型，增量和最终快照更新不会让建议自行展开。
    private var showsSuggestions: Binding<Bool> {
        Binding(get: { turn.showsSuggestions }, set: { _ in model.toggleSuggestions(id: turn.id) })
    }

    var body: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            if !turn.hidesUserMessage {
                ChatUserBubble(message: turn.userMessage, model: model, service: service, editResend: editResend)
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
                    if turn.status == .done || turn.status == .streaming {
                        Button {
                            model.toggleReading(id: turn.id, lookAhead: lookAhead)
                        } label: {
                            Label(model.reading.turnID == turn.id && model.reading.isReading ? "停止朗读" : "朗读回复",
                                  systemImage: model.reading.turnID == turn.id && model.reading.isReading ? "stop.fill" : "speaker.wave.2")
                        }
                        // 服务检查尚未完成时，本机朗读仍可用；由 canRead 统一判断实际可读能力。
                        .disabled(!model.reading.canRead || turn.reply.isEmpty)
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
    let editResend: () -> Void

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
                    // 操作只回填草稿；用户确认发送后才新增轮次，不修改这条历史。
                    Button(action: editResend) {
                        Label("编辑文字重发", systemImage: "square.and.pencil")
                    }
                    .disabled(!model.canEditResend)
                    .accessibilityIdentifier("chat.editResend.\(audioId)")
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

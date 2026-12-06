import Combine
import Foundation

/// 历史读取与 AI 能力独立；同一模型管理正式快照、当前流和媒体，避免刷新覆盖正在生成的回复。
@MainActor
final class ChatHistoryModel: ObservableObject {
    @Published private(set) var conversation: ChatConversationDetail?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var selectedAudioId: String?
    @Published private(set) var isLoadingAudio = false
    @Published private(set) var audioErrorMessage: String?
    @Published private(set) var turns: [ChatTurnState] = []
    @Published var draft = ""
    @Published private(set) var isSending = false
    @Published private(set) var capabilities: ChatCapabilities?
    @Published private(set) var isCheckingCapabilities = false
    @Published private(set) var capabilityMessage: String?
    let reading: ChatReadingModel
    let voice: ChatVoiceInputModel
    let images: ChatImageInputModel
    private var imageObservation: AnyCancellable?
    private var voiceObservation: AnyCancellable?
    private var voiceSendTask: Task<Void, Never>?
    private var readingObservation: AnyCancellable?
    private var streamTask: Task<Void, Never>?
    private var generation = UUID()
    private var activeTurnID: String?
    private var sendBaseline: Set<String> = []

    var maxTextLength: Int { min(2_000, capabilities?.maxTextLength ?? 2_000) }
    /// 语音转写完成交接回合时仍处于 processing，所以共享门控不包含 voice.isBusy。
    private var canStartTurn: Bool {
        conversation != nil && !isLoading && !isSending && capabilities?.configured == true
            && !isCheckingCapabilities && (turns.isEmpty || turns.last?.status == .done)
    }
    // 选图期间不启动自动发送语音，避免未明确确认的图片被另一种输入模式顺带发送。
    var canRecordVoice: Bool {
        canStartTurn && capabilities?.transcriptionAvailable == true && images.items.isEmpty && !images.isBusy
    }
    var canSelectImages: Bool {
        canStartTurn && !voice.isBusy && voice.file == nil && !images.isBusy
            && capabilities?.visionAvailable == true
    }
    var canSend: Bool {
        canStartTurn && !voice.isBusy && voice.file == nil && images.isReady
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.items.isEmpty)
            && (images.items.isEmpty || capabilities?.visionAvailable == true)
            && draft.utf16.count <= maxTextLength
    }

    func canRetry(_ turn: ChatTurnState) -> Bool {
        !isLoading && !isSending && !voice.isBusy && capabilities?.configured == true && !isCheckingCapabilities
            && turn.id == turns.last?.id && (turn.status == .failed || turn.status == .pending)
    }

    let audio = LessonAudioPlayer()
    let conversationId: String
    private let service: ChatService
    private var audioObservation: AnyCancellable?
    private var audioTask: Task<Void, Never>?
    private var audioGeneration = UUID()

    init(conversationId: String, service: ChatService, reading: ChatReadingModel? = nil,
         voice: ChatVoiceInputModel? = nil) {
        self.conversationId = conversationId
        self.service = service
        self.images = ChatImageInputModel(service: service)
        self.reading = reading ?? ChatReadingModel(service: service.ttsService)
        self.voice = voice ?? ChatVoiceInputModel(
            recorder: LessonRecorder(directoryProvider: ChatRecordingFile.directory), service: service
        )
        // 子对象通知转发给页面；播放器和朗读能力的变化都能立即更新对应按钮。
        audioObservation = audio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        readingObservation = self.reading.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        voiceObservation = self.voice.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        imageObservation = self.images.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        self.voice.canBegin = { [weak self] in self?.canRecordVoice == true }
        self.voice.onWillRecord = { [weak self] in self?.stopAudio(); self?.reading.stop() }
        self.voice.onText = { [weak self] text in
            guard let self = self else { return }
            // 保留已有键盘草稿，追加识别结果；此回调绝不调用 send()。
            self.draft = self.draft.isEmpty ? text : self.draft + "\n" + text
        }
        self.voice.onVoice = { [weak self] text, recording, result in
            self?.enqueueVoice(text: text, recording: recording, result: result) == true
        }
    }

    func load() async {
        guard !isLoading, !isSending, !voice.isBusy else { return }
        let request = generation
        isLoading = true
        errorMessage = nil
        defer { if generation == request { isLoading = false } }
        do {
            let value = try await service.conversation(id: conversationId)
            try Task.checkCancellation()
            guard generation == request else { return }
            restore(value, confirmsSend: false)
        } catch is CancellationError {
            // 离页造成的取消不覆盖已读历史，也不显示服务端错误。
        } catch {
            guard generation == request else { return }
            errorMessage = "对话历史加载失败，请重试。"
        }
    }

    /// 页面出现时独立查询三个接口。历史仍可在 AI 或 TTS 未配置时正常阅读。
    func activate() async {
        async let history: Void = load()
        async let capability: Void = refreshCapabilities()
        async let speech: Void = reading.refreshCapability()
        _ = await (history, capability, speech)
    }

    func refreshCapabilities() async {
        guard !isCheckingCapabilities else { return }
        let request = generation
        isCheckingCapabilities = true
        capabilityMessage = nil
        defer { if request == generation { isCheckingCapabilities = false } }
        do {
            let value = try await service.capabilities()
            try Task.checkCancellation()
            guard request == generation else { return }
            capabilities = value
            capabilityMessage = value.configured ? nil : ChatListModel.unavailableMessage
        } catch {
            guard request == generation else { return }
            capabilities = nil
            capabilityMessage = "无法检查 AI 聊天服务，请重试；历史仍可回看。"
        }
    }

    func send() async {
        guard canSend, let attachments = images.takeReady() else { return }
        // 同步接管全部图片后才启动 SSE，双击发送不会创建两个共享附件的回合。
        let turn = ChatTurnState(text: draft, key: UUID(), attachments: attachments)
        sendBaseline = Set(conversation?.turns.map(\.id) ?? [])
        turns.append(turn)
        await run(turn)
    }

    /// 先同步接管文件和占用发送槽，再调度 SSE，防止转写回调与另一次点击同时新建回合。
    /// 文件从输入面板移交给此回合，之后无论断线还是返回 failed 都由气泡提供原请求重试。
    private func enqueueVoice(text: String, recording: ChatRecordingFile, result: ChatTranscription) -> Bool {
        guard canStartTurn, images.items.isEmpty, !images.isBusy,
              let audioID = recording.audioID, !audioID.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf16.count <= maxTextLength else { return false }
        let turn = ChatTurnState(text: text, key: UUID(), recording: recording, transcription: result)
        sendBaseline = Set(conversation?.turns.map(\.id) ?? [])
        turns.append(turn)
        isSending = true
        activeTurnID = turn.id
        let request = generation
        voiceSendTask = Task { [weak self] in
            guard let self = self, self.generation == request, !Task.isCancelled else { return }
            await self.run(turn)
            // 离页取消后可能已启动新回合；旧任务不能清空新任务的句柄。
            if !Task.isCancelled { self.voiceSendTask = nil }
        }
        return true
    }

    func retry(id: String) async {
        guard let turn = turns.first(where: { $0.id == id }), canRetry(turn) else { return }
        await run(turn)
    }

    func toggleSuggestions(id: String) {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return }
        turns[index].showsSuggestions.toggle()
    }

    func toggleReading(id: String, lookAhead: Bool) {
        guard !voice.isBusy else { return }
        if reading.turnID == id, reading.isReading { reading.stop(); return }
        guard let turn = turns.first(where: { $0.id == id }),
              turn.status == .done || (isSending && activeTurnID == id) else { return }
        stopAudio()
        reading.start(turnID: id, text: turn.reply, final: turn.status == .done, lookAhead: lookAhead)
    }

    private func run(_ turn: ChatTurnState) async {
        stopAudio()
        reading.stop()
        generation = UUID()
        let request = generation
        isSending = true
        activeTurnID = turn.id
        errorMessage = nil
        if let index = turns.firstIndex(where: { $0.id == turn.id }) {
            turns[index].status = .pending
            turns[index].reply = ""
            turns[index].suggestion = nil
            turns[index].failureMessage = nil
        }
        // 模型持有消费任务，离页时可真正取消 SSE；不是仅退出 for-await 循环留下连接。
        let task = Task<Void, Never> { [weak self] in
            guard let self = self else { return }
            await self.consume(turn, request: request)
        }
        streamTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        if generation == request {
            isSending = false
            activeTurnID = nil
            streamTask = nil
        }
    }

    private func consume(_ turn: ChatTurnState, request: UUID) async {
        // result 是终态，协议错误也可能提前退出；无论哪个分支结束，都取消本轮消费任务和连接。
        defer { if request == generation { streamTask?.cancel() } }
        do {
            let stream: AsyncStream<Result<SSEEvent, APIError>>
            if let key = turn.idempotencyKey {
                stream = try service.sendTurn(conversationID: conversationId, text: turn.input, key: key,
                                              audioID: turn.localAudioID, imageIDs: turn.localImages.map(\.id))
            } else if let id = turn.serverID {
                stream = try service.retryTurn(conversationID: conversationId, turnID: id)
            } else { throw APIError.invalidResponse }
            var parser = ChatStreamPreview()
            for await value in stream {
                try Task.checkCancellation()
                guard request == generation else { return }
                switch try ChatStreamEvent.parse(value.get()) {
                case .delta(let text):
                    let preview = try parser.append(text)
                    guard let index = turns.firstIndex(where: { $0.id == turn.id }) else { throw APIError.invalidResponse }
                    let previous = turns[index].reply
                    let wasReading = reading.turnID == turn.id
                    guard preview.utf8.starts(with: previous.utf8) else { throw APIError.invalidResponse }
                    turns[index].reply = preview
                    if !preview.isEmpty { turns[index].status = .streaming }
                    if wasReading && reading.turnID == turn.id {
                        // 组合重音可能接在上次的 e 后面，不能用 Character 数量截断，否则会漏读重音。
                        reading.append(String(decoding: preview.utf8.dropFirst(previous.utf8.count), as: UTF8.self))
                    }
                case .reset:
                    parser = ChatStreamPreview()
                    reading.stop()
                    if let index = turns.firstIndex(where: { $0.id == turn.id }) {
                        turns[index].reply = ""
                        turns[index].status = .pending
                    }
                case .failure(let error):
                    throw error
                case .result(let detail):
                    guard detail.id == conversationId else { throw APIError.invalidResponse }
                    let authoritative: ChatTurn?
                    if let serverID = turn.serverID {
                        authoritative = detail.turns.first { $0.id == serverID }
                    } else {
                        authoritative = detail.turns.first {
                            !sendBaseline.contains($0.id) && $0.userText == turn.input
                                && $0.audioId == turn.localAudioID
                                && $0.images.map(\.id) == turn.localImages.map(\.id) && $0.replyLanguage == "english"
                        }
                    }
                    guard let authoritative = authoritative else { throw APIError.invalidResponse }
                    // 最终全文可能修正预览；只有前缀一致才能补尾，否则停止，避免朗读两份矛盾正文。
                    if reading.turnID == turn.id {
                        let finalText = authoritative.reply ?? ""
                        if authoritative.status == .completed && finalText.utf8.starts(with: parser.reply.utf8) {
                            reading.append(String(decoding: finalText.utf8.dropFirst(parser.reply.utf8.count), as: UTF8.self), final: true)
                        } else { reading.stop() }
                    }
                    restore(detail, confirmsSend: true, confirmedTurnID: authoritative.id)
                    // 语音发送与键盘草稿独立，即使碰巧同文也不能清空尚未发送的草稿。
                    if authoritative.status == .completed, turn.audioID == nil, draft == turn.input { draft = "" }
                    activeTurnID = nil
                    // 正式结果已经落库，无需继续等连接 EOF；之后的断线不能把完成态改回失败。
                    return
                }
            }
            try Task.checkCancellation()
            guard request == generation else { return }
            throw APIError.network(URLError(.networkConnectionLost))
        } catch {
            guard request == generation else { return }
            reading.stop()
            if let index = turns.firstIndex(where: { $0.id == turn.id }) {
                turns[index].status = .failed
                turns[index].failureMessage = error is CancellationError
                    ? "连接已停止，原输入已保留。请刷新状态或重试。"
                    : "\(error.localizedDescription) 原输入已保留，可重试。"
            } else {
                errorMessage = "\(error.localizedDescription) 请刷新确认服务器状态。"
            }
        }
    }

    private func restore(_ detail: ChatConversationDetail, confirmsSend: Bool, confirmedTurnID: String? = nil) {
        let old = turns
        conversation = detail
        turns = detail.turns.map { turn in
            // result 确认原发送时优先复用本地气泡身份；GET 可能已先展示同一轮正式历史。
            let local = turn.id == confirmedTurnID ? old.first(where: { $0.id == activeTurnID }) : nil
            if var existing = local ?? old.first(where: { $0.serverID == turn.id }) {
                existing.restore(turn)
                if confirmsSend { existing.idempotencyKey = nil }
                return existing
            }
            return ChatTurnState(turn: turn)
        }
        // GET 不含幂等键，不能凭相同正文断言本地发送已经确认。保留独立待确认请求供原键重放。
        if !confirmsSend {
            let unresolved = old.filter { $0.idempotencyKey != nil && $0.serverID == nil }.map { pending in
                var pending = pending
                pending.hidesUserMessage = detail.turns.contains {
                    !sendBaseline.contains($0.id) && $0.userText == pending.input
                        && $0.audioId == pending.localAudioID
                        && $0.images.map(\.id) == pending.localImages.map(\.id) && $0.replyLanguage == "english"
                }
                return pending
            }
            turns.append(contentsOf: unresolved)
        }
    }

    func deactivate() {
        generation = UUID()
        voice.suspend()
        images.suspend()
        voiceSendTask?.cancel()
        voiceSendTask = nil
        streamTask?.cancel()
        streamTask = nil
        if let id = activeTurnID, let index = turns.firstIndex(where: { $0.id == id }) {
            turns[index].status = .failed
            turns[index].failureMessage = "连接已停止，原输入已保留。请刷新状态或重试。"
        }
        activeTurnID = nil
        isSending = false
        isLoading = false
        isCheckingCapabilities = false
        stopAudio()
        reading.deactivate()
    }

    func toggleAudio(id: String) {
        guard !voice.isBusy else { return }
        reading.stop()
        if selectedAudioId == id, isLoadingAudio { return }
        if selectedAudioId == id, audio.isReady {
            audio.togglePlayback()
            return
        }
        stopAudio()
        selectedAudioId = id
        isLoadingAudio = true
        let generation = audioGeneration
        audioTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                if self.audioGeneration == generation {
                    self.isLoadingAudio = false
                    self.audioTask = nil
                }
            }
            do {
                let fileURL = try await self.service.downloadAudio(id: id)
                // 下载后离页或改点另一段录音时，必须删除无人接管的临时文件。
                guard !Task.isCancelled, self.audioGeneration == generation else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                try await self.audio.prepare(fileURL: fileURL, positionMs: 0, playWhenReady: true)
            } catch {
                guard self.audioGeneration == generation else { return }
                self.audio.reset()
                if !(error is CancellationError) {
                    self.audioErrorMessage = "录音加载失败，请重试。"
                }
            }
        }
    }

    /// 同一页面最多播放一段；返回列表、切 Tab 或进入后台都取消下载并释放本机临时音频。
    func stopAudio() {
        audioGeneration = UUID()
        audioTask?.cancel()
        audioTask = nil
        audio.reset()
        selectedAudioId = nil
        isLoadingAudio = false
        audioErrorMessage = nil
    }

    deinit {
        voiceSendTask?.cancel()
        audioTask?.cancel()
        streamTask?.cancel()
    }
}

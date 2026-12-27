import AVFoundation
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
    // 这是给当前页面的一次性提示，不是历史字段。页面未在监听时不会保留事件供下次重播。
    private let userBubbleInsertion = PassthroughSubject<String, Never>()
    var userBubbleInsertions: AnyPublisher<String, Never> { userBubbleInsertion.eraseToAnyPublisher() }
    @Published var draft = ""
    @Published private(set) var resendDraft: ChatResendDraft?
    let replyPreferences: ChatReplyPreferences
    private var preferenceObservation: AnyCancellable?
    private var autoReadObservation: AnyCancellable?
    // 页面提供当前前瞻偏好；开始一轮时再保存快照，避免中途改设置改变队列播放规则。
    var readingLookAhead = false
    private var activeReadingLookAhead = false
    @Published private(set) var isSending = false
    @Published private(set) var capabilities: ChatCapabilities?
    @Published private(set) var isCheckingCapabilities = false
    @Published private(set) var capabilityMessage: String?
    // 看图后台探测使用独立任务与代次；发送语音改变 generation 时不应取消看图刷新。
    private var visionCapabilityTask: Task<Void, Never>?
    private var capabilityGeneration = UUID()
    private let waitForVision: () async throws -> Void

    /// 未检查、请求失败与两个布尔能力关闭分别解释，避免把网络故障误说成麦克风不可用。
    var voiceCapabilityMessage: String? {
        if isCheckingCapabilities { return "正在检查语音服务…" }
        guard let capabilities = capabilities else {
            return capabilityMessage ?? "尚未检查语音服务，请点击「检查语音服务」。"
        }
        if !capabilities.configured {
            return "语音输入不可用：后端聊天服务未配置完成（configured=false），请检查聊天提供商配置。"
        }
        if !capabilities.transcriptionAvailable {
            return "语音输入不可用：后端转写服务未就绪（transcriptionAvailable=false），请检查转写提供商配置。"
        }
        return nil
    }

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
    // 同步连接独立于发送 generation：收到远端事件不能取消本端 POST 或让发送槽一直占用。
    let synchronization: ChatConversationSync
    private let syncClientID: UUID
    @Published private(set) var syncNotice: String?
    private var activeSyncTurnID: String?
    // 空 delta 也是“远端已开始重试”的证据；即使尚无正文，也不能让旧 failed 快照盖掉等待态。
    private var remoteRetryingTurnIDs: Set<String> = []

    var maxTextLength: Int { min(2_000, capabilities?.maxTextLength ?? 2_000) }
    /// 语音转写完成交接回合时仍处于 processing，所以共享门控不包含 voice.isBusy。
    private var canStartTurn: Bool {
        conversation != nil && !isLoading && !isSending && capabilities?.configured == true
            && !isCheckingCapabilities && (turns.isEmpty || turns.last?.status == .done || turns.last?.isTranscribing == true)
    }
    // 选图期间不启动自动发送语音，避免未明确确认的图片被另一种输入模式顺带发送。
    var canRecordVoice: Bool {
        canStartTurn && capabilities?.transcriptionAvailable == true && images.items.isEmpty && !images.isBusy
            && resendDraft == nil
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
            && (resendDraft == nil || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// 可以先编辑再检查服务；只在录音、上传或发送占用草稿时禁止覆盖。
    var canEditResend: Bool {
        !isLoading && !isSending && !voice.isBusy && voice.file == nil && !images.isBusy
    }

    @discardableResult
    func prepareResend(id: String) -> Bool {
        guard canEditResend, let turn = turns.first(where: { $0.id == id }),
              let restored = ChatResendDraft(turn: turn),
              images.restoreReferences(restored.images, localData: restored.localImageData) else { return false }
        // 所有附件校验成功后才替换文字；这里只填草稿，必须由用户再按发送才创建新轮次。
        resendDraft = restored
        draft = restored.text
        voice.usesVoice = false
        return true
    }

    func removeResendAudio() {
        // 用户可明确移除原音频，文字与图片仍留在输入框；历史轮次完全不变。
        resendDraft = nil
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
    // 字典只保存真实毫秒数，不保存音频 Data 或文件；未知、损坏或下载失败的时长保持 nil。
    @Published private(set) var audioDurationMs: [String: Int] = [:]
    private var audioDurationOrder: [String] = []
    private var audioDurationTasks: [String: (id: UUID, task: Task<Int?, Never>)] = [:]
    private let readAudioDuration: (URL) async throws -> Int
    private static let audioDurationCacheLimit = 256

    init(conversationId: String, service: ChatService, reading: ChatReadingModel? = nil,
         voice: ChatVoiceInputModel? = nil, synchronization: ChatConversationSync? = nil,
         replyPreferences: ChatReplyPreferences? = nil,
         readAudioDuration: @escaping (URL) async throws -> Int = { url in
             // AVURLAsset 只读取媒体信息，不创建播放器，也不会激活音频会话或自动发声。
             let duration = try await AVURLAsset(url: url).load(.duration)
             guard duration.seconds.isFinite, duration.seconds > 0,
                   duration.seconds < Double(Int.max / 1_000) else { throw APIError.invalidResponse }
             return Int(duration.seconds * 1_000)
         },
         waitForVision: @escaping () async throws -> Void = { try await Task.sleep(nanoseconds: 3_000_000_000) }) {
        // 可注入等待让 XCTest 精确推进后台刷新，不必实际等候提供商的几十秒探测。
        self.waitForVision = waitForVision
        self.readAudioDuration = readAudioDuration
        self.replyPreferences = replyPreferences ?? .shared
        self.conversationId = conversationId
        self.service = service
        let clientID = UUID()
        self.syncClientID = clientID
        self.synchronization = synchronization ?? ChatConversationSync(
            conversationID: conversationId,
            fetch: { try await service.conversation(id: conversationId) },
            subscribe: { try service.events(conversationID: conversationId, lastSeq: $0, clientID: clientID) }
        )
        self.images = ChatImageInputModel(service: service)
        self.reading = reading ?? ChatReadingModel(service: service.ttsService)
        // 默认聊天录音器提供本地实时转写预览；权限被拒时仍保留录音和服务器最终转写。
        // XCTest 继续通过 voice 参数注入假录音器，不会触发麦克风或 Speech 权限。
        self.voice = voice ?? ChatVoiceInputModel(recorder: ChatLiveRecorder(), service: service)
        // 子对象通知转发给页面；播放器和朗读能力的变化都能立即更新对应按钮。
        audioObservation = audio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        readingObservation = self.reading.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        voiceObservation = self.voice.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        imageObservation = self.images.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // 页面通过父模型观察共享偏好，返回其他缓存会话时也立即显示最新选择。
        preferenceObservation = self.replyPreferences.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // @Published 在属性真正写入前通知，所以直接使用回调携带的新值。
        // 关闭时同步清空队列；重新开启只影响下一次发送，不恢复这一轮，避免用户刚停止就再次出声。
        autoReadObservation = self.replyPreferences.$autoReadReplies.removeDuplicates().sink { [weak self] enabled in
            if !enabled { self?.reading.stop() }
        }
        self.voice.canBegin = { [weak self] in self?.canRecordVoice == true }
        self.voice.onWillRecord = { [weak self] in
            self?.stopAudio()
            self?.reading.stop()
        }
        self.voice.onText = { [weak self] text in
            guard let self = self else { return }
            // 保留已有键盘草稿，追加识别结果；此回调绝不调用 send()。
            self.draft = self.draft.isEmpty ? text : self.draft + "\n" + text
        }
        self.voice.onRecordingSaved = { [weak self] recording in
            guard let self = self, !self.turns.contains(where: { $0.recording === recording }) else { return }
            var turn = ChatTurnState(text: "", key: UUID())
            turn.recording = recording
            turn.isTranscribing = true
            turn.replyLanguage = self.replyPreferences.language
            self.turns.append(turn)
        }
        self.voice.onRecordingDiscarded = { [weak self] in
            self?.turns.removeAll { $0.isTranscribing }
        }
        self.voice.onConfirmText = { [weak self] text in
            guard let self = self, self.canStartTurn, !self.images.isBusy,
                  text.utf16.count <= self.maxTextLength else { return false }
            // 确认文字使用独立快照，不覆盖用户在录音前已有的键盘草稿。
            var turn = ChatTurnState(text: text, key: UUID())
            turn.replyLanguage = self.replyPreferences.language
            self.sendBaseline = Set(self.conversation?.turns.map(\.id) ?? [])
            self.turns.append(turn)
            self.isSending = true
            self.activeTurnID = turn.id
            let request = self.generation
            self.voiceSendTask = Task { [weak self] in
                guard let self = self, self.generation == request, !Task.isCancelled else { return }
                await self.run(turn, presentsNewUserBubble: true)
            }
            return true
        }
        self.voice.onVoice = { [weak self] text, recording, result in
            self?.enqueueVoice(text: text, recording: recording, result: result) == true
        }
        // 回调只弱引用页面模型，列表释放模型后同步器不会通过闭包把整个页面永久留在内存里。
        self.synchronization.onSnapshot = { [weak self] detail in
            guard let self = self else { return }
            // 同步器在 GET 期间暂停消费 SSE。新快照可校正重试状态，随后排队的事件再按 seq 应用。
            // 这也覆盖空 delta 在断线中丢失，以及重试终态已超出 64 条重放窗口的情况。
            for turn in detail.turns {
                if turn.status == .pending,
                   self.conversation?.turns.contains(where: { $0.id == turn.id && $0.status == .failed }) == true {
                    self.remoteRetryingTurnIDs.insert(turn.id)
                } else if turn.status != .pending {
                    self.remoteRetryingTurnIDs.remove(turn.id)
                }
            }
            self.restore(detail, confirmsSend: false)
            self.errorMessage = nil
        }
        self.synchronization.onEvent = { [weak self] event in self?.applySynchronizedEvent(event) }
        self.synchronization.onResetPreviews = { [weak self] in self?.resetRemotePreviews() }
        self.synchronization.onNotice = { [weak self] in self?.syncNotice = $0 }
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

    /// 先订阅再读取历史，ready 后还会全量对齐一次，覆盖初始 GET 与连接建立之间的变更。
    /// start 自身幂等，SwiftUI 的 task 与前台通知同时触发也只建立一条订阅。
    func activate() async {
        // SwiftUI task 已因离页被取消时，不能再建立独立于该 task 生命周期的订阅。
        guard !Task.isCancelled else { return }
        synchronization.start()
        async let history: Void = load()
        async let capability: Void = refreshCapabilities()
        async let speech: Void = reading.refreshCapability()
        _ = await (history, capability, speech)
    }

    func refreshCapabilities() async {
        guard !isCheckingCapabilities else { return }
        visionCapabilityTask?.cancel()
        capabilityGeneration = UUID()
        let request = capabilityGeneration
        isCheckingCapabilities = true
        capabilityMessage = nil
        defer { if request == capabilityGeneration { isCheckingCapabilities = false } }
        do {
            let value = try await service.capabilities()
            try Task.checkCancellation()
            guard request == capabilityGeneration else { return }
            capabilities = value
            capabilityMessage = value.configured ? nil
                : "后端聊天服务未配置完成（configured=false），请检查聊天提供商配置；历史仍可回看。"
            if value.visionPending == true { refreshPendingVision(request: request) }
        } catch {
            guard request == capabilityGeneration else { return }
            capabilities = nil
            capabilityMessage = ChatCapabilityDiagnostic.message(for: error)
        }
    }

    /// 能力接口已给出可信的语音结果后，只有看图状态需要后台更新。
    /// 不调用 refreshCapabilities，避免每三秒把 isCheckingCapabilities 置为 true 而打断录音。
    private func refreshPendingVision(request: UUID) {
        let wait = waitForVision
        visionCapabilityTask = Task { [weak self] in
            // 最多等待约两分钟；离页会取消任务，异常服务也不会造成永久轮询。
            for _ in 0..<40 {
                do {
                    try await wait()
                    try Task.checkCancellation()
                    guard let self = self, self.capabilityGeneration == request else { return }
                    let value = try await self.service.capabilities()
                    try Task.checkCancellation()
                    guard self.capabilityGeneration == request else { return }
                    self.capabilities = value
                    if value.visionPending != true { return }
                } catch {
                    // 看图刷新失败不能抹掉已成功获取的语音能力；用户重新进页或手动检查可再次刷新。
                    return
                }
            }
        }
    }

    func send() async {
        guard canSend, let attachments = images.takeReady() else { return }
        // 同步接管全部图片后才启动 SSE，双击发送不会创建两个共享附件的回合。
        let turn = ChatTurnState(text: draft, key: UUID(), attachments: attachments,
                                 resendDraft: resendDraft, replyLanguage: replyPreferences.language)
        sendBaseline = Set(conversation?.turns.map(\.id) ?? [])
        turns.append(turn)
        await run(turn, presentsNewUserBubble: true)
    }

    /// 页面收到一次性信号后再核对当前轮次；已结束、隐藏或让出末项的消息直接显示终态。
    /// 第一段流式内容可能先到，仍属于同一笔本地发送，不需要扫描整段历史。
    func canPresentUserBubbleInsertion(id: String) -> Bool {
        guard isSending, activeTurnID == id, let turn = turns.last, turn.id == id else { return false }
        return (turn.status == .pending || turn.status == .streaming)
            && turn.serverID == nil && turn.idempotencyKey != nil && !turn.isTranscribing && !turn.hidesUserMessage
    }

    /// 先同步接管文件和占用发送槽，再调度 SSE，防止转写回调与另一次点击同时新建回合。
    /// 文件从输入面板移交给此回合，之后无论断线还是返回 failed 都由气泡提供原请求重试。
    private func enqueueVoice(text: String, recording: ChatRecordingFile, result: ChatTranscription) -> Bool {
        guard canStartTurn, images.items.isEmpty, !images.isBusy,
              let audioID = recording.audioID, !audioID.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf16.count <= maxTextLength else { return false }
        var turn: ChatTurnState
        let wasInserted: Bool
        if let index = turns.firstIndex(where: { $0.isTranscribing && $0.recording === recording }) {
            wasInserted = false
            // 原气泡保留 id，只回填文字和媒体引用，不再播放入场动效。
            turn = turns[index]
            turn.input = text
            turn.localAudioID = audioID
            turn.transcription = result
            turn.isTranscribing = false
            turns[index] = turn
        } else {
            wasInserted = true
            turn = ChatTurnState(text: text, key: UUID(), recording: recording, transcription: result)
            turn.replyLanguage = replyPreferences.language
            turns.append(turn)
        }
        // 刚录完已知真实时长，回填后无需再下载音频才能显示秒数。
        cacheAudioDuration(recording.durationMs, id: audioID)
        sendBaseline = Set(conversation?.turns.map(\.id) ?? [])
        isSending = true
        activeTurnID = turn.id
        let request = generation
        voiceSendTask = Task { [weak self] in
            guard let self = self, self.generation == request, !Task.isCancelled else { return }
            // 已经展示过的转写占位不算新气泡，即使此时才开始发送。
            await self.run(turn, presentsNewUserBubble: wasInserted)
            // 离页取消后可能已启动新回合；旧任务不能清空新任务的句柄。
            if !Task.isCancelled { self.voiceSendTask = nil }
        }
        return true
    }

    func retry(id: String) async {
        guard let turn = turns.first(where: { $0.id == id }) else { return }
        if turn.isTranscribing { stopAudio(); await voice.retry()?.value; return }
        guard canRetry(turn) else { return }
        await run(turn)
    }

    /// 只丢弃本机失败记录，不向服务器发送删除请求；正式历史仍可通过刷新恢复。
    func discardFailedVoice(id: String) {
        guard !isSending, let turn = turns.first(where: { $0.id == id }) else { return }
        stopAudio()
        if turn.isTranscribing { voice.discard() }
        else if turn.status == .failed { turns.removeAll { $0.id == id } }
    }

    /// 返回实际切换后的状态，连点时也不用根据上一次绘制的值猜测是否展开。
    @discardableResult
    /// 直接返回模型中的开合状态，连点时不必用上一帧的按钮文字猜测方向。
    @discardableResult
    func toggleSuggestions(id: String) -> Bool? {
        guard let index = turns.firstIndex(where: { $0.id == id }) else { return nil }
        turns[index].showsSuggestions.toggle()
        return turns[index].showsSuggestions
    }

    func toggleReading(id: String, lookAhead: Bool) {
        guard !voice.isBusy else { return }
        // 手动选择拥有最高优先级；后续 delta 仅追加到用户选中的现有队列。
        if reading.turnID == id, reading.isReading { reading.stop(); return }
        guard let turn = turns.first(where: { $0.id == id }),
              turn.status == .done || (isSending && activeTurnID == id) else { return }
        stopAudio()
        // 手动接管当前流时也保存前瞻值，服务端 reset 后仍按本次手动选择重建队列。
        if activeTurnID == id { activeReadingLookAhead = lookAhead }
        reading.start(turnID: id, text: turn.reply, final: turn.status == .done, lookAhead: lookAhead)
    }

    private func run(_ turn: ChatTurnState, presentsNewUserBubble: Bool = false) async {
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
        // 重试也会进入 pending，但只有确实追加了新轮次的调用方才会发出入场信号。
        if presentsNewUserBubble, canPresentUserBubbleInsertion(id: turn.id) {
            userBubbleInsertion.send(turn.id)
        }
        // 只有本端发送和主动重试会进入 run：读取历史、订阅其他设备的消息都不会自动播放。
        // 空队列只在此创建一次，后续 delta 只追加文本；用户停止后 turnID 清空，后续片段不会重启。
        // canRead 包含本机朗读能力，因此不必等远端状态查询完成才开始接收待朗读文本。
        activeReadingLookAhead = readingLookAhead
        if replyPreferences.autoReadReplies, reading.canRead {
            reading.start(turnID: turn.id, text: "", final: false, lookAhead: activeReadingLookAhead)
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
            // 只有释放未确认气泡的临时位置，或订阅确已收到完成态时，才需要重新投影历史。
            // 已保存轮次的 retry 若断线，缓存 pending/failed 不能抹掉刚显示的网络错误和预览。
            let hasUnconfirmedAlias = activeSyncTurnID != nil && turn.serverID == nil
            let completedBySync = conversation?.turns.contains { $0.id == turn.serverID && $0.status == .completed } == true
            isSending = false
            activeTurnID = nil
            activeSyncTurnID = nil
            streamTask = nil
            if let detail = conversation, hasUnconfirmedAlias || completedBySync {
                restore(detail, confirmsSend: false)
            }
        }
    }

    private func consume(_ turn: ChatTurnState, request: UUID) async {
        // result 是终态，协议错误也可能提前退出；无论哪个分支结束，都取消本轮消费任务和连接。
        defer { if request == generation { streamTask?.cancel() } }
        do {
            let stream: AsyncStream<Result<SSEEvent, APIError>>
            if let key = turn.idempotencyKey {
                stream = try service.sendTurn(conversationID: conversationId, text: turn.input, key: key,
                                              audioID: turn.localAudioID, imageIDs: turn.localImages.map(\.id),
                                              clientID: syncClientID, replyLanguage: turn.replyLanguage)
            } else if let id = turn.serverID {
                stream = try service.retryTurn(conversationID: conversationId, turnID: id, clientID: syncClientID)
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
                    // reset 清除已排队的旧预览；仍绑定本轮的队列会继续接收重写后的新文本。
                    if reading.turnID == turn.id {
                        reading.start(turnID: turn.id, text: "", final: false, lookAhead: activeReadingLookAhead)
                    }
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
                                && $0.images.map(\.id) == turn.localImages.map(\.id)
                                && $0.replyLanguage == turn.replyLanguage.rawValue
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
                    if authoritative.status == .completed {
                        if let sentDraft = turn.resendDraft {
                            // 只清理这次提交的草稿；若用户已经编辑了后续内容，保留其文字与原录音。
                            if resendDraft?.id == sentDraft.id, draft == turn.input {
                                draft = ""
                                resendDraft = nil
                            }
                        } else if turn.audioID == nil, draft == turn.input, resendDraft == nil {
                            draft = ""
                        }
                    }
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

    private func restore(_ incoming: ChatConversationDetail, confirmsSend: Bool, confirmedTurnID: String? = nil) {
        let old = turns
        // Detail 没有 seq，GET 与 SSE 的先后不能代表数据的新旧；终态及新 ID 必须做单调合并。
        let detail = conversation?.merging(incoming) ?? incoming
        remoteRetryingTurnIDs.subtract(detail.turns.filter { $0.status == .completed }.map(\.id))
        conversation = detail
        let active = isSending && !confirmsSend ? old.first(where: { $0.id == activeTurnID }) : nil
        activeSyncTurnID = active.flatMap { local in
            local.serverID ?? detail.turns.first(where: { matchesUnconfirmed($0, local: local) })?.id
        }
        var restored = detail.turns.map { turn in
            // 本端仍在发送时只保留一个展示气泡，created/completed 比 POST result 先到也不重复渲染。
            // 同文匹配仅临时共用展示位置，不设置 serverID、不清幂等键；只有 POST result 能确认归属。
            if let active = active, turn.id == activeSyncTurnID { return active }
            let local = turn.id == confirmedTurnID ? old.first(where: { $0.id == activeTurnID }) : nil
            if var existing = local ?? old.first(where: { $0.serverID == turn.id }) {
                let preview = existing.reply
                let wasStreaming = existing.status == .streaming
                existing.restore(turn)
                // 普通 GET 读不到未落库正文；不能让它把仍有效的远端预览擦掉。
                // 断线、seq 缺口和正式失败会先显式清预览，因此不会把不连续片段拼接在一起。
                if !confirmsSend, turn.status != .completed,
                   wasStreaming || remoteRetryingTurnIDs.contains(turn.id) {
                    existing.reply = preview
                    // 远端重试的空 delta 已建立 pending，即使正文尚未到达也要保留。
                    existing.status = wasStreaming ? .streaming : .pending
                    existing.failureMessage = nil
                    existing.suggestion = nil
                }
                if confirmsSend { existing.idempotencyKey = nil }
                return existing
            }
            return ChatTurnState(turn: turn)
        }
        if !confirmsSend {
            // GET 不含幂等键，未确认请求仍保留原键；离线后同文历史仅隐藏重复用户正文。
            let rendered = Set(restored.map(\.id))
            let unresolved = old.filter {
                $0.idempotencyKey != nil && $0.serverID == nil && !rendered.contains($0.id)
            }.map { pending in
                var pending = pending
                pending.hidesUserMessage = detail.turns.contains { matchesUnconfirmed($0, local: pending) }
                return pending
            }
            restored.append(contentsOf: unresolved)
        }
        turns = restored
    }

    private func matchesUnconfirmed(_ turn: ChatTurn, local: ChatTurnState) -> Bool {
        !local.isTranscribing && !sendBaseline.contains(turn.id) && turn.userText == local.input
            && turn.audioId == local.localAudioID && turn.images.map(\.id) == local.localImages.map(\.id)
            && turn.replyLanguage == local.replyLanguage.rawValue
    }

    private func applySynchronizedEvent(_ event: ChatConversationEvent) {
        switch event {
        case .ready: break
        case .turn(_, let turn):
            guard let detail = conversation else { return }
            if turn.status != .pending { remoteRetryingTurnIDs.remove(turn.id) }
            if turn.status != .pending,
               let index = turns.firstIndex(where: { $0.serverID == turn.id }),
               turns[index].id != activeTurnID, turns[index].status != .done {
                // 正式终态替换临时预览，尤其 failed 的 reply=null 不能残留上一尝试的片段。
                turns[index].restore(turn)
            }
            restore(detail.merging(turn), confirmsSend: false)
        case .delta(_, let turnID, let text):
            guard turnID != activeSyncTurnID,
                  let index = turns.firstIndex(where: { $0.serverID == turnID }),
                  turns[index].id != activeTurnID, turns[index].status != .done else { return }
            // seq 去重在同步器完成，此处再按 turnId 定位唯一气泡。远端正文绝不触发本端朗读。
            remoteRetryingTurnIDs.insert(turnID)
            turns[index].reply = text.isEmpty ? "" : turns[index].reply + text
            turns[index].status = text.isEmpty ? .pending : .streaming
            turns[index].failureMessage = nil
            turns[index].suggestion = nil
        }
    }

    private func resetRemotePreviews() {
        for index in turns.indices where turns[index].id != activeTurnID {
            if let saved = turns[index].serverTurn,
               turns[index].status == .streaming || remoteRetryingTurnIDs.contains(saved.id) {
                // delta 不在重放缓存内，清掉文字，但保留“远端正在重试”的证据直到正式终态到达。
                turns[index].restore(saved)
                if remoteRetryingTurnIDs.contains(saved.id), saved.status != .completed {
                    turns[index].status = .pending
                    turns[index].reply = ""
                    turns[index].suggestion = nil
                }
            }
        }
    }

    func deactivate() {
        // 停止连接和退避等待，但保留已应用游标，返回会话或前台时携带 lastSeq 续传。
        synchronization.stop()
        generation = UUID()
        // 时长请求和播放请求相互独立；离页统一取消，旧请求完成后也不能写入缓存。
        audioDurationTasks.values.forEach { $0.task.cancel() }
        audioDurationTasks.removeAll()
        // 离页或切账号时同时使能力请求失效，防止迟到结果重新开放旧页面的录音入口。
        capabilityGeneration = UUID()
        visionCapabilityTask?.cancel()
        visionCapabilityTask = nil
        voice.suspend()
        images.suspend()
        voiceSendTask?.cancel()
        voiceSendTask = nil
        streamTask?.cancel()
        streamTask = nil
        let active = turns.first(where: { $0.id == activeTurnID })
        let hasUnconfirmedAlias = activeSyncTurnID != nil && active?.serverID == nil
        let completedBySync = conversation?.turns.contains { $0.id == active?.serverID && $0.status == .completed } == true
        if let id = activeTurnID, let index = turns.firstIndex(where: { $0.id == id }) {
            turns[index].status = .failed
            turns[index].failureMessage = "连接已停止，原输入已保留。请刷新状态或重试。"
        }
        activeTurnID = nil
        activeSyncTurnID = nil
        isSending = false
        if let detail = conversation, hasUnconfirmedAlias || completedBySync {
            restore(detail, confirmsSend: false)
        }
        isLoading = false
        isCheckingCapabilities = false
        stopAudio()
        reading.deactivate()
    }

    /// 历史语音行在 .task(id: audioID) 中调用。相同 ID 的并发请求共用一个任务；
    /// 这里只读取时长，既不选择音频行也不创建播放器，失败时仍让界面显示“时长未知”。
    func loadAudioDuration(id: String) async {
        guard !Task.isCancelled, audioDurationMs[id] == nil else { return }
        if let pending = audioDurationTasks[id] {
            _ = await pending.task.value
            return
        }
        let request = UUID()
        let service = service
        let readDuration = readAudioDuration
        let task = Task<Int?, Never> {
            do {
                let fileURL = try await service.downloadAudio(id: id)
                // 下载成功即建立 defer：读取失败、取消、离页等所有出口都删除这个临时文件。
                defer { try? FileManager.default.removeItem(at: fileURL) }
                try Task.checkCancellation()
                let duration = try await readDuration(fileURL)
                try Task.checkCancellation()
                return duration > 0 ? duration : nil
            } catch {
                // 时长是辅助信息；读取失败不覆盖聊天错误，也不会阻止用户随后手动播放。
                return nil
            }
        }
        audioDurationTasks[id] = (request, task)
        let duration = await task.value
        guard audioDurationTasks[id]?.id == request else { return }
        audioDurationTasks[id] = nil
        if let duration = duration { cacheAudioDuration(duration, id: id) }
    }

    private func cacheAudioDuration(_ duration: Int, id: String) {
        guard duration > 0 else { return }
        // 即使用户连续查看大量历史，也只保留最近 256 个数字，完全不保留媒体文件。
        audioDurationOrder.removeAll { $0 == id }
        audioDurationOrder.append(id)
        audioDurationMs[id] = duration
        if audioDurationOrder.count > Self.audioDurationCacheLimit {
            audioDurationMs[audioDurationOrder.removeFirst()] = nil
        }
    }

    /// 转写前只有本机文件。播放器会删除它接管的文件，因此回放副本，绝不消耗重试所需的原件。
    func toggleLocalRecording(id: String) {
        guard !voice.isHolding, let recording = turns.first(where: { $0.id == id })?.recording else { return }
        if selectedAudioId == id, audio.isReady { audio.togglePlayback(); return }
        stopAudio()
        reading.stop()
        selectedAudioId = id
        isLoadingAudio = true
        let attempt = audioGeneration
        audioTask = Task { [weak self] in
            guard let self = self else { return }
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
            do {
                try FileManager.default.copyItem(at: recording.url, to: copy)
                try Task.checkCancellation()
                guard self.audioGeneration == attempt else { throw CancellationError() }
                try await self.audio.prepare(fileURL: copy, positionMs: 0, playWhenReady: true)
            } catch {
                try? FileManager.default.removeItem(at: copy)
                guard self.audioGeneration == attempt else { return }
                self.audioErrorMessage = "录音暂时无法播放，请重试。"
            }
            if self.audioGeneration == attempt { self.isLoadingAudio = false }
        }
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
                // 正式播放已经读取过真实时长，直接填同一份数字缓存，之后渲染历史无需再下载。
                guard !Task.isCancelled, self.audioGeneration == generation else { return }
                self.cacheAudioDuration(self.audio.durationMs, id: id)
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
        audioDurationTasks.values.forEach { $0.task.cancel() }
        voiceSendTask?.cancel()
        audioTask?.cancel()
        streamTask?.cancel()
    }
}

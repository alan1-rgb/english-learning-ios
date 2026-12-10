import Combine
import Foundation

/// 聊天录音器可以额外提供本机识别预览；课文录音器和既有测试替身不必实现这个可选协议。
/// 文本只供录音中展示，message 说明权限或设备限制，二者都不能替代服务器最终转写。
@MainActor
protocol ChatLivePreviewRecording: LessonRecordingDevice {
    var onPreview: ((String, String?) -> Void)? { get set }
}

/// 手指、权限、录音文件和网络有各自的生命周期；代次防止旧权限/旧上传回调覆盖新录音。
/// 此对象随 ChatHistoryModel 保留，离页后仍能重试，本次登录结束才释放本地录音。
@MainActor
final class ChatVoiceInputModel: ObservableObject {
    enum Phase: Equatable { case idle, permission, recording, ready, processing, confirming, failed }
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var gesture = ChatRecordingGesture()
    @Published private(set) var durationMs = 0
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 24)
    @Published private(set) var message: String?
    @Published private(set) var permissionDenied = false
    @Published private(set) var file: ChatRecordingFile?
    @Published private(set) var mode: ChatTranscriptionMode = .voice
    @Published var usesVoice = false
    // 预览与最终 transcript 分开保存；取消、松手或开始新一轮时清空，避免误用为发送正文。
    @Published private(set) var livePreview = ""
    @Published private(set) var livePreviewMessage: String?

    // 页面提供能力和回合门控；闭包用弱引用绑定父模型，避免循环持有。
    var canBegin: () -> Bool = { true }
    var onWillRecord: (() -> Void)?
    // 松手就通知历史建立气泡；回调只交接引用，不提前上传或释放录音。
    var onRecordingSaved: ((ChatRecordingFile) -> Void)?
    var onRecordingDiscarded: (() -> Void)?
    // 转文字先进入确认页；只有确认按钮才提交，编辑按钮只把文字交给输入框。
    @Published var confirmationText = ""
    var onConfirmText: ((String) -> Bool)?
    var onText: ((String) -> Void)?
    var onVoice: ((String, ChatRecordingFile, ChatTranscription) -> Bool)?
    private let recorder: any LessonRecordingDevice
    private let service: any ChatTranscribing
    private var recordingURL: URL?
    private var generation = UUID()
    private var permissionTask: Task<Void, Never>?
    private var processingTask: Task<Void, Never>?
    private var cachedResult: ChatTranscription?

    init(recorder: any LessonRecordingDevice, service: any ChatTranscribing) {
        self.recorder = recorder
        self.service = service
        recorder.onUpdate = { [weak self] elapsed, level in self?.update(elapsed: elapsed, level: level) }
        recorder.onFailure = { [weak self] message in self?.interrupt(message: message) }
    }

    var isHolding: Bool { gesture.isHolding }
    var isBusy: Bool { phase == .permission || phase == .recording || phase == .processing || phase == .confirming }
    var showsTextConfirmation: Bool { mode == .text && file != nil && !isHolding }
    var showsOverlay: Bool { isHolding || showsTextConfirmation }
    var canRecord: Bool { !isBusy && file == nil && canBegin() }
    var canRetry: Bool { file != nil && !isBusy && canBegin() }

    /// 长按识别后立即登记 holding，再异步弹权限框；提前松手会废弃本次代次。
    /// 不允许默默替换失败录音，必须先重试或明确丢弃旧文件。
    @discardableResult
    func beginPress() -> Task<Void, Never>? {
        guard canRecord else { return nil }
        generation = UUID()
        let attempt = generation
        gesture.begin()
        phase = .permission
        message = nil
        permissionDenied = false
        durationMs = 0
        mode = .voice
        levels = Array(repeating: 0, count: 24)
        livePreview = ""
        livePreviewMessage = recorder is any ChatLivePreviewRecording ? "正在准备本地识别…" : "本机实时预览不可用，松开后仍可识别文字。"
        if let previewRecorder = recorder as? any ChatLivePreviewRecording {
            // 每轮重新绑定代次。即使系统识别服务在取消后送来旧文字，也不能污染下一轮。
            previewRecorder.onPreview = { [weak self] text, message in
                guard let self = self, self.generation == attempt, self.isHolding,
                      self.phase == .permission || self.phase == .recording else { return }
                self.livePreview = text
                self.livePreviewMessage = message
            }
        }
        let task = Task { [weak self] in
            guard let self = self else { return }
            let granted = await self.recorder.requestPermission()
            guard self.generation == attempt, self.gesture.isHolding, !Task.isCancelled else { return }
            self.permissionTask = nil
            guard granted else {
                self.permissionDenied = true
                self.clearLivePreview()
                self.gesture.reset()
                self.phase = .failed
                self.message = "麦克风权限未开启，请在系统设置中允许访问麦克风。"
                return
            }
            self.onWillRecord?()
            do {
                self.recordingURL = try self.recorder.start()
                self.phase = .recording
            } catch {
                self.clearLivePreview()
                self.gesture.reset()
                self.phase = .failed
                self.message = "无法开始录音：\(error.localizedDescription)"
            }
        }
        permissionTask = task
        return task
    }

    func move(x: Double, y: Double, width: Double) { gesture.move(x: x, y: y, width: width) }

    /// 松手时同步关闭硬件并决定动作；异步任务只上传已经关闭、验证通过的完整 m4a。
    @discardableResult
    func endPress(timedOut: Bool = false) -> Task<Void, Never>? {
        guard isHolding else { return nil }
        if phase == .permission { cancelHold(); return nil }
        // 波形是每 100ms 采样一次，不能拿旧采样判断刚满 1 秒的录音，应直接读取硬件。
        refreshDuration()
        guard phase == .recording,
              let action = gesture.finish(durationMs: durationMs, timedOut: timedOut) else { return nil }
        if action == .discard {
            discardActiveRecording()
            message = durationMs < ChatRecordingGesture.minimumDurationMs ? "说话时间太短，请至少录制 1 秒。" : "已取消录音。"
            return nil
        }
        mode = action == .transcribe ? .text : .voice
        clearLivePreview()
        guard saveRecording() else { return nil }
        if mode == .voice, let file = file { onRecordingSaved?(file) }
        return retry()
    }

    @discardableResult
    func retry() -> Task<Void, Never>? {
        guard canRetry, let file = file else { return nil }
        let attempt = UUID()
        generation = attempt
        phase = .processing
        message = nil
        let task = Task { [weak self] in
            guard let self = self else { return }
            do {
                // 成功转写但回合门控暂时关闭时复用结果，避免再次上传同一份音频。
                let result: ChatTranscription
                if let cached = self.cachedResult { result = cached }
                else { result = try await self.service.transcribe(fileURL: file.url, mode: self.mode) }
                try Task.checkCancellation()
                guard self.generation == attempt else { return }
                let text = try result.text(for: self.mode)
                self.cachedResult = result
                if self.mode == .text {
                    // 保留文件直到用户确认或取消；转写成功本身不能发送，也不能直接改动原草稿。
                    self.confirmationText = text
                    self.phase = .confirming
                    self.processingTask = nil
                    return
                } else {
                    file.audioID = result.audioId
                    guard self.onVoice?(text, file, result) == true else {
                        throw APIError.invalidRequest("当前无法新增回合，录音与转写已保留，请稍后重试。")
                    }
                }
                // 普通发送由回合接管文件；转文字已回填草稿，此处释放本地音频。
                self.file = nil
                self.cachedResult = nil
                self.phase = .idle
                self.gesture.reset()
            } catch {
                guard self.generation == attempt else { return }
                self.phase = .failed
                self.message = "\(error.localizedDescription) 本地录音已保留，可重试或丢弃。"
            }
            if self.generation == attempt { self.processingTask = nil }
        }
        processingTask = task
        return task
    }

    /// UIKit 的 touchesCancelled 与系统手势抢占不等于“松手发送”，必须直接取消。
    func cancelHold() {
        guard isHolding else { return }
        generation = UUID()
        permissionTask?.cancel()
        permissionTask = nil
        discardActiveRecording()
        message = "已取消录音。"
    }

    /// 确认页的三个动作明确分开，防止“编辑”也触发发送或取消后迟到转写复活页面。
    func confirmText() {
        guard phase == .confirming, !confirmationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let text = confirmationText
        phase = .ready
        guard onConfirmText?(text) == true else {
            phase = .confirming
            message = "当前无法发送，请稍后重试或编辑文字。"
            return
        }
        discard()
    }

    func editConfirmedText() {
        guard phase == .confirming else { return }
        onText?(confirmationText)
        usesVoice = false
        phase = .ready
        discard()
    }

    func cancelTextConfirmation() {
        guard showsTextConfirmation else { return }
        generation = UUID()
        processingTask?.cancel()
        processingTask = nil
        phase = .ready
        discard()
    }

    func dismissMessage() { message = nil }

    func discard() {
        guard !isBusy else { return }
        confirmationText = ""
        onRecordingDiscarded?()
        file = nil
        cachedResult = nil
        phase = .idle
        message = nil
        gesture.reset()
    }

    /// 后台、离页、系统音频中断只保存录音，不自动发送；下次回来仍可由用户重试。
    func suspend() { interrupt(message: "操作已暂停，录音已保留，可重试继续。") }

    private func interrupt(message: String) {
        clearLivePreview()
        generation = UUID()
        permissionTask?.cancel()
        permissionTask = nil
        processingTask?.cancel()
        processingTask = nil
        if phase == .confirming { return }
        if phase == .recording, saveRecording(), mode == .voice, let file = file {
            onRecordingSaved?(file)
        }
        gesture.reset()
        if file != nil { phase = .failed; self.message = message }
        else { phase = .idle }
    }

    private func update(elapsed: TimeInterval, level: Float) {
        guard phase == .recording else { return }
        // 非有限值不能转换成 Int；先限幅到 120 秒，防止坏设备回调导致溢出。
        if elapsed.isFinite { durationMs = Int(min(120, max(0, elapsed)) * 1_000) }
        levels.removeFirst()
        levels.append(level.isFinite ? min(1, max(0, level)) : 0)
        if durationMs >= ChatRecordingGesture.maximumDurationMs { endPress(timedOut: true) }
    }

    private func refreshDuration() {
        if let elapsed = recorder.currentDuration, elapsed.isFinite {
            durationMs = Int(min(120, max(0, elapsed)) * 1_000)
        }
    }

    private func saveRecording() -> Bool {
        guard let url = recordingURL else { return false }
        recordingURL = nil
        do {
            try recorder.stop()
            refreshDuration()
            guard durationMs >= ChatRecordingGesture.minimumDurationMs else {
                throw APIError.invalidRequest("录音不足 1 秒，请重新录制。")
            }
            file = ChatRecordingFile(url: url, durationMs: durationMs)
            phase = .ready
            return true
        } catch {
            // stop 未通过解码验证的文件不可重发；只清理本轮文件，并保留可理解的提示。
            try? FileManager.default.removeItem(at: url)
            phase = .failed
            gesture.reset()
            message = error.localizedDescription
            return false
        }
    }

    private func clearLivePreview() {
        // 移除回调只是第一道保护；已经排队的回调还会核对代次与 holding，不能恢复旧预览。
        (recorder as? any ChatLivePreviewRecording)?.onPreview = nil
        livePreview = ""
        livePreviewMessage = nil
    }

    private func discardActiveRecording() {
        clearLivePreview()
        if let url = recordingURL {
            try? recorder.stop()
            recordingURL = nil
            try? FileManager.default.removeItem(at: url)
        }
        gesture.reset()
        phase = .idle
    }

    deinit {
        permissionTask?.cancel()
        processingTask?.cancel()
        // 正常离页先 suspend 关闭设备；这里兜底清理未交给 ChatRecordingFile 的文件。
        if let url = recordingURL { try? FileManager.default.removeItem(at: url) }
    }
}

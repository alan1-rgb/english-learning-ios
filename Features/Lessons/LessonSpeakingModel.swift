import Combine
import Foundation

/// 由本次登录的 LessonsService 持有，页面销毁后仍可找回未上传草稿。
/// 不使用静态全局缓存，因此下一次登录不会看到上一账号的录音或使用上一账号的服务。
@MainActor
final class LessonSpeakingStore {
    private var models: [String: LessonSpeakingModel] = [:]

    func model(lessonId: String, service: any LessonSpeakingServing) -> LessonSpeakingModel {
        if let model = models[lessonId] { return model }
        let model = LessonSpeakingModel(lessonId: lessonId, service: service, recorder: LessonRecorder())
        models[lessonId] = model
        return model
    }
}

/// idle 也包括“已录好、尚未上传”；文件是否存在与网络阶段分开，失败不会清空本地录音。
enum SpeakingPhase: Equatable {
    case idle, recording, uploading, transcribing, done, failed
}

/// 步骤描述用户当前要做的事；SpeakingPhase 仍负责原有录音、上传和转写状态。
/// 两者分开后，网络错误可以留在录音步骤重试，不必把三块内容同时铺开。
enum SpeakingStep: Int, CaseIterable {
    case listen = 1, record, compare

    var title: String {
        switch self {
        case .listen: return "听原句"
        case .record: return "录音"
        case .compare: return "对比"
        }
    }
}

@MainActor
final class LessonSpeakingModel: ObservableObject {
    static let comparisonNotice = "仅比较转写文本与参考句的词序，不是发音评分"

    private struct Draft {
        var phase: SpeakingPhase = .idle
        // 步骤随本句草稿保存，关闭半屏再回来时不会把待重试录音当作新练习。
        var step: SpeakingStep = .listen
        var fileURL: URL?
        var durationMs = 0
        // 文件存在不代表录制成功；只有 stop 验证通过，才允许把它作为音频上传。
        var isValidRecording = false
        // 一次录音使用一个键；网络失败重试沿用它，重录才创建新键，避免重复历史记录。
        var uploadKey = UUID()
        var recording: LessonRecording?
        var message: String?
    }

    @Published private(set) var target: SpeakingTarget?
    @Published private var drafts: [SpeakingTarget: Draft] = [:]
    @Published private(set) var capabilities: SpeakingCapabilities?
    @Published private(set) var capabilityMessage: String? = "正在检查跟读服务…"
    @Published private(set) var isChecking = false
    @Published private(set) var isRequestingPermission = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var isPlaying = false
    /// 原始限幅采样（0...1），保持既有电平单元测试边界兼容。
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 24)
    /// 经轻量 EMA 平滑（`prev * 0.35 + raw * 0.65`）后的音量序列，供 `AppVoiceWaveformView` 20Hz 渲染。
    @Published private(set) var smoothedLevels: [Float] = Array(repeating: 0, count: 24)
    @Published private(set) var history: [LessonRecording] = []
    @Published private(set) var historyMessage: String?
    @Published private(set) var isLoadingHistory = false

    let lessonId: String
    private let service: any LessonSpeakingServing
    private let recorder: any LessonRecordingDevice
    private let wait: () async throws -> Void
    private let pollLimit: Int
    // 生命周期代次阻止权限弹窗、上传或轮询的迟到结果改写新句子。
    private var generation = UUID()
    private var capabilityGeneration = UUID()
    private var historyGeneration = UUID()
    var onWillUseAudio: (() -> Void)?

    init(lessonId: String, service: any LessonSpeakingServing,
         recorder: any LessonRecordingDevice, pollLimit: Int = 40,
         wait: @escaping () async throws -> Void = { try await Task.sleep(nanoseconds: 1_500_000_000) }) {
        self.lessonId = lessonId
        self.service = service
        self.recorder = recorder
        self.pollLimit = max(0, pollLimit)
        self.wait = wait
        recorder.onUpdate = { [weak self] elapsed, level in self?.updateMeter(elapsed: elapsed, level: level) }
        recorder.onPlaybackFinished = { [weak self] in self?.isPlaying = false }
        recorder.onFailure = { [weak self] message in
            guard let self = self else { return }
            self.stopForInterruption(message)
        }
    }

    var phase: SpeakingPhase { draft.phase }
    var step: SpeakingStep { draft.step }

    /// 点击“开始练习”只进入录音步骤，不隐式请求麦克风；大录音键才真正启动设备。
    func prepareRecording() {
        guard let target = target, !isBusy, !isRequestingPermission else { return }
        var value = drafts[target] ?? Draft()
        value.step = .record
        drafts[target] = value
    }

    // 进入重录步骤还没有替换文件；只有新录音成功启动才会清掉旧 recording。
    // 因此允许用户取消重录并返回原来的完整对比，而不要求再录一遍。
    var canReviewResult: Bool {
        result?.status == "COMPLETED" && result?.transcript != nil && !isBusy && !isRequestingPermission
    }

    func reviewResult() {
        guard canReviewResult, let target = target else { return }
        drafts[target]?.phase = .done
        drafts[target]?.step = .compare
        drafts[target]?.message = nil
    }

    /// 下一句由课文的原始顺序决定；最后一句不回绕，也不启动自动循环。
    /// 不接触 LessonModel 的正文索引，因此半屏连练不会移动背后的阅读位置。
    func nextTarget(in targets: [SpeakingTarget]) -> SpeakingTarget? {
        guard step == .compare, !isRequestingPermission, let target = target,
              let index = targets.firstIndex(of: target), targets.indices.contains(index + 1) else { return nil }
        return targets[index + 1]
    }

    func selectNext(in targets: [SpeakingTarget]) {
        guard let next = nextTarget(in: targets) else { return }
        select(next)
    }

    /// 用户主动停录时先同步封存文件，再复用原来的上传/转写流程。
    /// 关闭、后台和系统中断仍调用 stopRecording，只留草稿，避免离开后意外上传。
    func finishRecording() async {
        guard phase == .recording else { return }
        stopRecording()
        await submit()
    }
    var fileURL: URL? { draft.fileURL }
    var durationMs: Int { draft.durationMs }
    var result: LessonRecording? { draft.recording }
    var message: String? { draft.message }
    var canRecord: Bool { capabilities?.transcriptionAvailable == true && target != nil && !isBusy && !isRequestingPermission }
    var isBusy: Bool { phase == .recording || phase == .uploading || phase == .transcribing }
    var canSubmit: Bool { capabilities?.transcriptionAvailable == true && draft.isValidRecording && fileURL != nil && durationMs > 0 && !isBusy && !isRequestingPermission }
    var maximumDurationMs: Int { min(120_000, max(1, capabilities?.maxDurationMs ?? 120_000)) }
    private var draft: Draft { target.flatMap { drafts[$0] } ?? Draft() }

    func recordings(for target: SpeakingTarget) -> [LessonRecording] {
        history.filter { matches($0, target: target) }
    }

    func select(_ selection: SpeakingTarget) {
        guard target != selection else { return }
        suspend()
        target = selection
        levels = Array(repeating: 0, count: 24)
        smoothedLevels = Array(repeating: 0, count: 24)
    }

    func close() {
        suspend()
        // 取消尚未真正开始的重录时，重开直接恢复已有对比和“下一句”；未完成草稿仍留在第二步。
        reviewResult()
        target = nil
    }

    func refreshCapability() async {
        guard !isChecking else { return }
        let request = UUID()
        capabilityGeneration = request
        isChecking = true
        // 重新检查期间先关闭入口，避免沿用已经失效的可用状态。
        capabilities = nil
        capabilityMessage = "正在检查跟读服务…"
        defer { if capabilityGeneration == request { isChecking = false } }
        do {
            let value = try await service.capabilities()
            try Task.checkCancellation()
            guard capabilityGeneration == request else { return }
            capabilities = value
            capabilityMessage = value.transcriptionAvailable ? nil : "跟读转写暂不可用，请稍后重试。"
        } catch {
            guard capabilityGeneration == request else { return }
            capabilityMessage = "无法检查跟读服务，请重试。"
        }
    }

    func refreshHistory() async {
        guard !isLoadingHistory else { return }
        let request = UUID()
        historyGeneration = request
        isLoadingHistory = true
        historyMessage = nil
        defer { if historyGeneration == request { isLoadingHistory = false } }
        do {
            let values = try await service.recordings(lessonId: lessonId)
            try Task.checkCancellation()
            guard historyGeneration == request else { return }
            // 不清空已知新记录：列表请求可能早于本机刚完成的上传。
            var merged = values.filter { $0.lessonId == lessonId }
            for item in drafts.values.compactMap(\.recording) {
                // 已完成结果不可被稍早发出的列表响应降级；其余情况优先采用服务器最新状态。
                if item.status == "COMPLETED" || !merged.contains(where: { $0.id == item.id }) {
                    merged.removeAll { $0.id == item.id }
                    merged.insert(item, at: 0)
                }
            }
            history = merged
        } catch {
            guard historyGeneration == request else { return }
            historyMessage = "历史录音加载失败，请重试。"
        }
    }

    func startRecording() async {
        guard canRecord, let target = target else { return }
        // 即使通过恢复草稿入口直接重录，权限失败也应留在录音步骤显示重试提示。
        prepareRecording()
        let attempt = UUID()
        generation = attempt
        isRequestingPermission = true
        permissionDenied = false
        defer { if generation == attempt { isRequestingPermission = false } }
        let granted = await recorder.requestPermission()
        guard generation == attempt, self.target == target, !Task.isCancelled else { return }
        guard granted else {
            permissionDenied = true
            fail(target, "麦克风权限未开启，请在系统设置中允许访问麦克风。")
            AppHaptics.error()
            return
        }
        stopPlayback()
        onWillUseAudio?()
        do {
            let url = try recorder.start()
            // 新文件成功创建之后才替换旧草稿；权限拒绝或设备启动失败不会丢掉旧录音。
            let previous = drafts[target]?.fileURL
            drafts[target] = Draft(phase: .recording, step: .record, fileURL: url)
            levels = Array(repeating: 0, count: 24)
            smoothedLevels = Array(repeating: 0, count: 24)
            // 课文跟读正式开录时发出中等触觉反馈。
            AppHaptics.medium()
            if let previous = previous, previous != url { try? FileManager.default.removeItem(at: previous) }
        } catch {
            fail(target, "录音启动失败，请检查麦克风后重试。")
            AppHaptics.error()
        }
    }

    func stopRecording() {
        guard phase == .recording, let target = target else { return }
        do {
            try recorder.stop()
            guard (drafts[target]?.durationMs ?? 0) > 0 else {
                fail(target, "录音太短，请重新录制。")
                AppHaptics.warning()
                return
            }
            drafts[target]?.isValidRecording = true
            drafts[target]?.phase = .idle
            drafts[target]?.message = "录音草稿已保留，可继续上传转写，或重新录制。"
            AppHaptics.light()
        } catch {
            fail(target, "录音未能完成，请重录；已有文件仍保留在本机。")
            AppHaptics.error()
        }
    }

    func togglePlayback() {
        guard !isBusy, !isRequestingPermission, let url = fileURL, let target = target else { return }
        if isPlaying { stopPlayback(); return }
        onWillUseAudio?()
        do {
            try recorder.play(url: url)
            isPlaying = true
        } catch {
            // 播放失败不应把已经完成的转写变成失败；只更新提示。
            drafts[target]?.message = "录音暂时无法回放，可以重试或重新录制。"
        }
    }

    func stopPlayback() {
        recorder.stopPlayback()
        isPlaying = false
    }

    /// 上传失败保留文件与幂等键；转写失败保留 recording.id，下次直接重试转写。
    func submit() async {
        guard canSubmit, let target = target, let fileURL = fileURL else { return }
        stopPlayback()
        let attempt = UUID()
        generation = attempt
        drafts[target]?.message = nil
        do {
            var recording: LessonRecording
            if let existing = drafts[target]?.recording {
                recording = existing
            } else {
                let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size > 0, size <= min(RecordingMultipart.maximumBytes, capabilities?.maxRecordingBytes ?? 0) else {
                    throw APIError.invalidRequest("录音文件为空或超过服务限制，请重新录制。")
                }
                drafts[target]?.phase = .uploading
                recording = try await service.upload(
                    lessonId: lessonId, target: target, fileURL: fileURL,
                    durationMs: durationMs, idempotencyKey: draft.uploadKey
                )
                try validateAttempt(attempt)
                try validate(recording, target: target)
                drafts[target]?.recording = recording
                upsert(recording)
            }
            drafts[target]?.phase = .transcribing
            recording = try await service.transcribe(recordingId: recording.id)
            try validateAttempt(attempt)
            try validate(recording, target: target, expectedID: drafts[target]?.recording?.id)
            accept(recording, for: target)
            // POST 通常直接返回终态。仅 PROCESSING 轮询 GET，不重复 POST 触发提供商调用。
            for _ in 0..<pollLimit where recording.status == "PROCESSING" {
                try await wait()
                try validateAttempt(attempt)
                let values = try await service.recordings(lessonId: lessonId)
                try validateAttempt(attempt)
                if let updated = values.first(where: { $0.id == recording.id }) {
                    try validate(updated, target: target, expectedID: recording.id)
                    recording = updated
                    accept(recording, for: target)
                }
            }
            try validateAttempt(attempt)
            switch recording.status {
            case "COMPLETED":
                guard recording.transcript != nil else { throw APIError.invalidResponse }
                drafts[target]?.phase = .done
                // 只有拿到可用转写才前进到对比；上传、轮询及失败都留在第二步。
                drafts[target]?.step = .compare
                AppHaptics.success()
            case "UNAVAILABLE":
                capabilities = nil
                capabilityMessage = "跟读转写暂不可用，请稍后重试。"
                fail(target, "转写服务暂不可用，录音已保留。")
                AppHaptics.error()
            case "PROCESSING":
                fail(target, "转写仍在处理中，录音已保留，请稍后重试。")
                AppHaptics.warning()
            default:
                fail(target, "转写失败，录音已保留，请重试转写。")
                AppHaptics.error()
            }
        } catch {
            // 换句或离页会在 suspend 中设置提示；旧请求不可再覆盖它。
            guard generation == attempt else { return }
            let uploaded = drafts[target]?.recording != nil
            fail(target, uploaded ? "转写未完成，录音已保留，请重试转写。" : "上传失败，本地录音已保留，请重试上传。")
            AppHaptics.error()
        }
    }

    /// 失活时先结束录音并保留文件；不在权限弹窗关闭后或重新进入前台时自动开始录音。
    func suspend() {
        generation = UUID()
        isRequestingPermission = false
        if phase == .recording { stopRecording() }
        if phase == .uploading || phase == .transcribing, let target = target {
            fail(target, "操作已暂停，录音已保留，可重试继续。")
        }
        stopPlayback()
    }

    private func updateMeter(elapsed: TimeInterval, level: Float) {
        guard phase == .recording, let target = target, elapsed.isFinite else { return }
        // 先在浮点数域内限幅，再转 Int，避免异常设备回调中的极大负数造成整数溢出。
        drafts[target]?.durationMs = min(maximumDurationMs, Int(min(120, max(0, elapsed)) * 1_000))
        let clamped: Float = level.isFinite ? min(1, max(0, level)) : 0
        levels.removeFirst()
        levels.append(clamped)
        // 同步更新轻量 EMA 平滑序列，供课文跟读界面 20Hz Canvas 波形复用。
        let previousSmoothed = smoothedLevels.last ?? 0
        let smoothed = AppVoiceWaveformMath.emaSmooth(previous: previousSmoothed, raw: clamped)
        smoothedLevels.removeFirst()
        smoothedLevels.append(smoothed)
        if elapsed * 1_000 >= Double(maximumDurationMs) {
            stopRecording()
            // 达到时长上限也走自动提交。异步任务真正开始前核对代次和草稿键，
            // 防止用户恰好下滑关闭、换句或重录后，把旧任务提交到新的目标上。
            let stoppedGeneration = generation
            let stoppedKey = draft.uploadKey
            Task { [weak self] in
                guard let self = self, self.generation == stoppedGeneration,
                      self.target == target, self.draft.uploadKey == stoppedKey else { return }
                await self.submit()
            }
        }
    }

    private func stopForInterruption(_ message: String) {
        if phase == .recording {
            stopRecording()
            if let target = target { fail(target, message) }
        } else if let target = target {
            drafts[target]?.message = message
        }
        stopPlayback()
    }

    private func validateAttempt(_ attempt: UUID) throws {
        try Task.checkCancellation()
        guard generation == attempt else { throw CancellationError() }
    }

    private func matches(_ recording: LessonRecording, target: SpeakingTarget) -> Bool {
        recording.lessonId == lessonId && recording.contentVersion == target.contentVersion && recording.sentenceIndex == target.sentenceIndex
    }

    private func validate(_ recording: LessonRecording, target: SpeakingTarget, expectedID: String? = nil) throws {
        guard matches(recording, target: target), expectedID == nil || recording.id == expectedID else {
            throw APIError.invalidResponse
        }
    }

    private func fail(_ target: SpeakingTarget, _ message: String) {
        var value = drafts[target] ?? Draft()
        value.phase = .failed
        value.message = message
        drafts[target] = value
    }

    private func accept(_ recording: LessonRecording, for target: SpeakingTarget) {
        drafts[target]?.recording = recording
        upsert(recording)
    }

    private func upsert(_ recording: LessonRecording) {
        history.removeAll { $0.id == recording.id }
        history.insert(recording, at: 0)
    }
}

import Combine
import Foundation

/// 一页共用一份能力状态和一个展开目标，长课文不会为每一句重复查询能力。
/// 目标包含版本和索引，切换来源或离页后，旧请求不能把结果写到新句子下。
@MainActor
final class ExamplesModel: ObservableObject {
    @Published private(set) var capability: ExamplesCapability?
    @Published private(set) var isChecking = false
    @Published private(set) var capabilityError: String?
    @Published private(set) var target: ExamplesTarget?
    @Published private(set) var response: ExamplesResponse?
    @Published private(set) var isGenerating = false
    @Published private(set) var generationError: String?
    let reading: TTSReadingModel
    private let service: ExamplesService
    private var capabilityGeneration = UUID()
    private var generation = UUID()
    private var generationTask: Task<ExamplesResponse, Error>?

    init(service: ExamplesService, reading: TTSReadingModel? = nil) {
        self.service = service
        self.reading = reading ?? TTSReadingModel(service: service.ttsService)
    }

    var canOpen: Bool { !isChecking && capability?.canGenerate == true }
    var canGenerate: Bool { canOpen && target != nil && target?.validationMessage == nil && !isGenerating }

    var capabilityNotice: String? {
        if let error = capabilityError { return error }
        guard let capability = capability, !capability.canGenerate else { return nil }
        return capability.message.isEmpty ? "AI 例句暂时不可用，原文学习不受影响。" : capability.message
    }

    var generateTitle: String {
        if isGenerating { return "正在读取例句…" }
        if generationError != nil || (response != nil && response?.status != "ready") { return "重试获取例句" }
        return response == nil ? "获取 AI 例句" : "再次获取例句"
    }

    func refreshCapability() async {
        guard !isChecking else { return }
        close()
        let request = UUID()
        capabilityGeneration = request
        capability = nil
        capabilityError = nil
        isChecking = true
        defer { if capabilityGeneration == request { isChecking = false } }
        do {
            let value = try await service.capability()
            try Task.checkCancellation()
            guard capabilityGeneration == request else { return }
            capability = value
        } catch {
            guard capabilityGeneration == request, !Task.isCancelled, !(error is CancellationError) else { return }
            capabilityError = "无法查询 AI 例句服务：\(error.localizedDescription)"
        }
    }

    func open(_ target: ExamplesTarget) {
        guard canOpen, target.validationMessage == nil else { return }
        close()
        self.target = target
    }

    /// 课文 sheet 出现时自动读取现有接口；缓存命中与否仍由服务端决定，不另建客户端缓存。
    /// SwiftUI 可能重新执行 task：已有结果、已失败或目标已换句时不重复请求，失败只由重试按钮触发。
    func generateIfNeeded(for target: ExamplesTarget) async {
        guard self.target == target, response == nil, generationError == nil else { return }
        await generate()
    }

    func generate() async {
        // 主 actor 上先设置忙碌状态再 await，连续点击只能创建一个 POST。
        guard canGenerate, let target = target else { return }
        isGenerating = true
        generationError = nil
        response = nil
        reading.stop()
        let request = UUID()
        generation = request
        let task = Task { [service] in try await service.generate(target: target) }
        generationTask = task
        defer {
            if generation == request {
                isGenerating = false
                generationTask = nil
            }
        }
        do {
            // 调用者取消时也取消实际网络任务，不能只停止等待而让 POST 留在后台。
            let value = try await withTaskCancellationHandler(operation: {
                try await task.value
            }, onCancel: { task.cancel() })
            try Task.checkCancellation()
            guard generation == request, self.target == target else { return }
            response = value
        } catch {
            guard generation == request, !Task.isCancelled, !(error is CancellationError) else { return }
            generationError = "获取 AI 例句失败：\(error.localizedDescription)"
        }
    }

    /// 只朗读英文例句；关闭预读，不把其他例句或中文译文送进 TTS。
    func readExample(at index: Int) {
        guard let response = response, response.status == "ready", response.examples.indices.contains(index) else { return }
        reading.read(sentences: [(index: index, text: response.examples[index].text)], lookAhead: false)
    }

    func close() {
        generation = UUID()
        generationTask?.cancel()
        generationTask = nil
        isGenerating = false
        target = nil
        response = nil
        generationError = nil
        reading.deactivate()
    }

    func deactivate() {
        capabilityGeneration = UUID()
        capability = nil
        isChecking = false
        capabilityError = nil
        close()
    }

    deinit { generationTask?.cancel() }
}

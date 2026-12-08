import Combine
import Foundation

/// 每个选择项保留独立本地身份；服务端 ID 只有上传成功后才出现，不能拿本地 UUID 提交回合。
struct ChatImageAttachment: Identifiable {
    enum Phase: Equatable { case queued, uploading, uploaded, failed }
    let id = UUID()
    // 新选图片持有压缩数据；历史重发没有本地预览时使用空 Data，但 uploaded 引用仍可直接发送。
    // 空数据只用于已上传历史项，add 和 uploadPending 都会阻止把它当作新图片上传。
    let payload: ChatImagePayload
    var phase: Phase = .queued
    var progress: Double = 0
    var reference: ChatImage?
    var errorMessage: String?
}

/// 草稿图片与正在发送的轮次各自持有快照；删除草稿不会改变已经发出的幂等请求。
@MainActor
final class ChatImageInputModel: ObservableObject {
    static let maximumCount = 5
    @Published private(set) var items: [ChatImageAttachment] = []
    @Published private(set) var isImporting = false
    @Published private(set) var isUploading = false
    @Published var message: String?
    private let service: ChatService
    private var generation = UUID()
    private var uploadTask: Task<Void, Never>?

    init(service: ChatService) { self.service = service }

    var remainingCount: Int { Self.maximumCount - items.count }
    var isBusy: Bool { isImporting || isUploading }
    var isReady: Bool { !isBusy && items.allSatisfy { $0.phase == .uploaded && $0.reference != nil } }

    /// PhotosPicker 自身限制本次选择数量，这里再次检查已有草稿 + 新选择，覆盖相机及异步导入。
    @discardableResult
    func add(_ payload: ChatImagePayload) -> Bool {
        guard items.count < Self.maximumCount else {
            message = "每轮最多选择 5 张图片，请先删除一张再添加。"
            return false
        }
        guard !payload.data.isEmpty, payload.data.count <= ChatImageMultipart.maximumBytes else {
            message = "图片为空或处理后超过 5 MiB，请重新选择。"
            return false
        }
        items.append(ChatImageAttachment(payload: payload))
        return true
    }

    /// 编辑重发将历史引用放回同一图片草稿，仍参与五张上限、预览、移除与统一发送。
    /// 先整体校验再替换，避免非法旧数据只填入一半，或误覆盖用户已有草稿。
    @discardableResult
    func restoreReferences(_ references: [ChatImage], localData: [String: Data]) -> Bool {
        guard !isBusy, references.count <= Self.maximumCount,
              Set(references.map(\.id)).count == references.count,
              references.allSatisfy({ UUID(uuidString: $0.id)?.uuidString.lowercased() == $0.id }) else {
            message = "原消息的图片无法完整填回，请检查图片数量与引用。"
            return false
        }
        items = references.map { image in
            ChatImageAttachment(payload: ChatImagePayload(data: localData[image.id] ?? Data()),
                                phase: .uploaded, progress: 1, reference: image)
        }
        message = nil
        return true
    }

    /// 顺序导入并保持用户选择顺序。单张读取失败只提示该项，不丢掉此前成功读取的图片。
    @discardableResult
    func importImages(count: Int, load: (Int) async throws -> ChatImagePayload) async -> Bool {
        guard !isBusy, !Task.isCancelled else { return false }
        let accepted = min(count, remainingCount)
        message = count > remainingCount ? "每轮最多选择 5 张图片，超出的图片未添加。" : nil
        guard accepted > 0 else { return false }
        let request = generation
        isImporting = true
        defer { if generation == request { isImporting = false } }
        for index in 0..<accepted {
            do {
                let payload = try await load(index)
                try Task.checkCancellation()
                guard generation == request else { return false }
                add(payload)
            } catch {
                guard generation == request, !Task.isCancelled else { return false }
                message = "部分图片读取失败，已读取的图片仍保留。\(error.localizedDescription)"
            }
        }
        // 返回 false 表示离页/后台已让本次导入失效，调用方不得在迟到读取结束后自动启动上传。
        return generation == request && !Task.isCancelled
    }

    func remove(id: UUID) {
        // 上传任务用本地 ID 定位，删除后迟到的进度及响应会被忽略，不会复活已删除项。
        items.removeAll { $0.id == id }
        // 全部删除表示用户已经放弃这批附件，立即取消请求，不能让慢网继续锁住纯文字发送。
        // 仍有其他项时保留串行上传任务，它会按 ID 跳过被删除项，继续处理其余图片。
        if items.isEmpty && isUploading { suspend() }
    }

    /// 每次显式调用最多尝试每个待上传项一次；成功项永不重传，失败由用户点重试。
    func uploadPending() async {
        guard !Task.isCancelled, !isBusy, items.contains(where: { $0.phase != .uploaded }) else { return }
        // 新尝试换代，上一尝试排队中的进度通知不能覆盖本次从零开始的进度。
        generation = UUID()
        let request = generation
        isUploading = true
        let ids = items.filter { $0.phase != .uploaded }.map(\.id)
        let task = Task { [weak self] in
            guard let self = self else { return }
            for id in ids {
                guard !Task.isCancelled, self.generation == request else { return }
                guard let index = self.items.firstIndex(where: { $0.id == id }) else { continue }
                // 无本地数据的历史项已经是 uploaded，不应走到上传分支；异常时明确失败。
                let payload = self.items[index].payload
                guard !payload.data.isEmpty else {
                    self.items[index].phase = .failed
                    self.items[index].errorMessage = "缺少待上传的图片数据，请重新选择。"
                    continue
                }
                self.items[index].phase = .uploading
                self.items[index].progress = 0
                self.items[index].errorMessage = nil
                do {
                    let image = try await self.service.uploadImage(data: payload.data) { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self = self, self.generation == request,
                                  let index = self.items.firstIndex(where: { $0.id == id }),
                                  self.items[index].phase == .uploading else { return }
                            self.items[index].progress = max(self.items[index].progress, progress)
                        }
                    }
                    try Task.checkCancellation()
                    guard self.generation == request else { return }
                    guard let index = self.items.firstIndex(where: { $0.id == id }) else { continue }
                    // 服务端必须返回不同附件。若响应异常重复，不把不可发送的列表标记为就绪。
                    guard !self.items.contains(where: { $0.id != id && $0.reference?.id == image.id }) else {
                        throw APIError.invalidResponse
                    }
                    self.items[index].reference = image
                    self.items[index].phase = .uploaded
                    self.items[index].progress = 1
                } catch {
                    guard self.generation == request else { return }
                    if let index = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[index].phase = .failed
                        self.items[index].errorMessage = "上传未完成，图片已保留。\(error.localizedDescription)"
                    }
                    if Task.isCancelled { return }
                }
            }
        }
        uploadTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if generation == request {
            isUploading = false
            uploadTask = nil
        }
    }

    /// 仅在整个回合接管全部引用后清空草稿；网络发送失败由轮次快照负责重试，不再上传图片。
    func takeReady() -> [ChatImageAttachment]? {
        guard isReady else { return nil }
        let ready = items
        items = []
        message = nil
        return ready
    }

    func suspend() {
        generation = UUID()
        uploadTask?.cancel()
        uploadTask = nil
        isUploading = false
        isImporting = false
        for index in items.indices where items[index].phase == .uploading {
            items[index].phase = .failed
            items[index].errorMessage = "上传已暂停，图片已保留，请重试。"
        }
    }

    deinit { uploadTask?.cancel() }
}

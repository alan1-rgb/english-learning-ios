import Combine
import Foundation

/// 管理一条聊天回复的朗读生命周期；文本分句、预合成和播放顺序交给现有队列。
/// isReading 包含等待后续文本或音频的时间，不能把它理解成扬声器此刻一定在出声。
@MainActor
final class ChatReadingModel: ObservableObject {
    @Published private(set) var configured = false
    @Published private(set) var isChecking = false
    @Published private(set) var isReading = false
    @Published private(set) var notice: String?
    @Published private(set) var turnID: String?

    private let status: () async throws -> Bool
    private let prepare: TTSReadingModel.Prepare
    private var queue: TTSPlaybackQueue?
    // 朗读与能力查询各有独立代次：旧任务即使没有配合取消，也不能覆盖新状态。
    private var generation = UUID()
    private var capabilityGeneration = UUID()
    private var liveGroups: Set<UUID> = []

    init(status: @escaping () async throws -> Bool, prepare: @escaping TTSReadingModel.Prepare) {
        self.status = status
        self.prepare = prepare
    }

    convenience init(service: TTSService) {
        self.init(status: service.status) { text, started, done, failed in
            service.prepare(text: text, started: started, done: done, failed: failed)
        }
    }

    /// 刷新期间停止旧朗读，避免服务已经不可用时仍允许继续创建合成请求。
    func refreshCapability() async {
        capabilityGeneration = UUID()
        let request = capabilityGeneration
        stop()
        configured = false
        isChecking = true
        notice = nil
        defer { if request == capabilityGeneration { isChecking = false } }
        do {
            let available = try await status()
            try Task.checkCancellation()
            guard request == capabilityGeneration else { return }
            configured = available
            if !available { notice = "朗读服务尚未配置，暂时无法使用。" }
        } catch {
            guard request == capabilityGeneration, !Task.isCancelled else { return }
            notice = "无法查询朗读服务，请检查网络后重试。"
        }
    }

    /// text 是开始时已经收到的全文；此后 append 只接收新增片段，避免重复朗读。
    /// lookAhead 按本轮参数创建队列，即使页面偏好随后变化，也不会改变本轮播放规则。
    func start(turnID: String, text: String, final: Bool, lookAhead: Bool) {
        stop()
        guard configured else {
            notice = "朗读服务尚不可用，请先检查服务状态。"
            return
        }
        let request = generation
        notice = nil
        self.turnID = turnID
        isReading = true
        let newQueue = TTSPlaybackQueue(prepare: { [weak self] group, done in
            guard let self = self, self.generation == request else { return ChatDiscardedReadingGroup() }
            let identity = UUID()
            // 必须先登记身份：工厂可能在返回句柄之前就同步报告失败。
            self.liveGroups.insert(identity)
            let handle = self.prepare(group.text, {}, done, { [weak self] in
                guard let self = self, self.generation == request,
                      self.liveGroups.contains(identity) else { return }
                self.stop()
                self.notice = "朗读失败，请检查网络或稍后重试。"
            })
            // 已播完组的错误可能迟到；在释放底层资源前移除身份，避免误停下一组。
            return ChatReadingGroup(handle: handle, disposed: { [weak self] in
                guard let self = self, self.generation == request else { return }
                self.liveGroups.remove(identity)
            })
        }, finished: { [weak self] in
            guard let self = self, self.generation == request else { return }
            self.stop()
        }, lookAhead: lookAhead, grouping: .web)
        // append 会立即触发 prepare，因此必须先保存队列，确保同步失败也能 stop。
        // 队列负责补充释放 prepare 返回前尚未放入 current/next 的句柄。
        queue = newQueue
        newQueue.append(text, final: final)
    }

    /// final 关闭文本输入并冲刷不足两句的短尾；空的非 final 输入仍保持等待状态。
    func append(_ text: String, final: Bool = false) {
        queue?.append(text, final: final)
    }

    func stop() {
        // 先让回调失效并摘下队列，再释放资源；dispose 也可能同步产生旧事件。
        generation = UUID()
        let old = queue
        queue = nil
        liveGroups.removeAll()
        isReading = false
        turnID = nil
        old?.stop()
    }

    /// 页面离开后，迟到的能力响应也不能重新启用朗读。
    func deactivate() {
        capabilityGeneration = UUID()
        isChecking = false
        configured = false
        stop()
    }

    deinit {
        // 与现有朗读模型一致，把媒体资源的最终清理安排到主 actor。
        let old = queue
        Task { @MainActor in old?.stop() }
    }
}

/// 包装句柄只观察释放时机，不接管音频播放；队列仍是唯一决定何时 play 的对象。
@MainActor
private final class ChatReadingGroup: TTSPlaybackGroup {
    private let handle: any TTSPlaybackGroup
    private let disposed: () -> Void
    private var released = false

    init(handle: any TTSPlaybackGroup, disposed: @escaping () -> Void) {
        self.handle = handle
        self.disposed = disposed
    }

    func play() {
        guard !released else { return }
        handle.play()
    }

    func dispose() {
        guard !released else { return }
        released = true
        disposed()
        handle.dispose()
    }
}

/// 模型已消失或轮次已失效时仍返回合法句柄，但不会创建任何网络或音频资源。
@MainActor
private final class ChatDiscardedReadingGroup: TTSPlaybackGroup {
    func play() {}
    func dispose() {}
}

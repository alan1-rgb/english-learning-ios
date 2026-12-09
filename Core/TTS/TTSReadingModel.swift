import Combine
import Foundation

/// 页面只处理句子索引；本对象管理能力查询、单轮队列身份和错误提示。
/// 工厂可注入假网络/播放器，测试不需要扬声器、真实账号或 TTS 服务。
@MainActor
final class TTSReadingModel: ObservableObject {
    typealias Prepare = (String, @escaping () -> Void, @escaping () -> Void, @escaping () -> Void) -> any TTSPlaybackGroup
    @Published private(set) var configured = false
    @Published private(set) var isChecking = false
    @Published private(set) var isReading = false
    @Published private(set) var notice: String?
    @Published private(set) var currentSentenceIndex: Int?
    var onSentenceChange: ((Int?) -> Void)?
    // 系统朗读不依赖服务端能力查询；服务异常时仍允许本地声音接管。
    @Published private var localAllowed = false
    var canRead: Bool { configured || localAllowed }
    private var provider: TTSReadingProvider?
    private let status: () async throws -> Bool
    private let prepare: Prepare
    private var queue: TTSPlaybackQueue?
    private var generation = UUID()
    private var capabilityGeneration = UUID()
    private var playingGroup: UUID?
    private var liveGroups: Set<UUID> = []

    init(status: @escaping () async throws -> Bool, prepare: @escaping Prepare) {
        self.status = status
        self.prepare = prepare
    }

    convenience init(service: TTSService) {
        self.init(provider: TTSReadingProvider(service: service))
    }

    /// 与聊天共用服务端优先、本地兜底的策略，句子索引和高亮仍由本模型管理。
    convenience init(provider: TTSReadingProvider) {
        self.init(status: provider.status, prepare: provider.prepare)
        self.provider = provider
        localAllowed = true
        provider.onNotice = { [weak self] failure in
            self?.notice = failure.notice
            if failure == .unauthorized {
                self?.localAllowed = false
                self?.configured = false
            }
        }
    }

    func refreshCapability() async {
        capabilityGeneration = UUID()
        let request = capabilityGeneration
        if provider == nil { stop() }
        else { localAllowed = true }
        configured = false
        isChecking = true
        if !isReading { notice = nil }
        defer { if request == capabilityGeneration { isChecking = false } }
        do {
            let available = try await status()
            try Task.checkCancellation()
            guard request == capabilityGeneration else { return }
            configured = available
            notice = provider?.capabilityNotice
            if !available { notice = "朗读服务尚未配置，暂时无法使用。" }
        } catch {
            guard request == capabilityGeneration, !Task.isCancelled else { return }
            notice = provider == nil ? "无法查询朗读服务，请检查网络后重试。"
                : TTSFailure.classify(error).notice
        }
    }

    /// 传入课文原始索引，过滤空行后也不能让高亮错位。
    /// 课文模式刻意不套用聊天的 2 句/40 字符规则：一句一个请求，才能准确切换高亮。
    func read(sentences: [(index: Int, text: String)], lookAhead: Bool) {
        stop()
        guard canRead else {
            notice = "朗读服务尚不可用，请先检查服务状态。"
            return
        }
        let entries = sentences.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !entries.isEmpty else { return }
        let request = generation
        notice = nil
        isReading = true
        let newQueue = TTSPlaybackQueue(prepare: { [weak self] group, done in
            guard let self = self else { return TTSDiscardedGroup() }
            let index = entries[group.sentenceRange.lowerBound].index
            let identity = UUID()
            self.liveGroups.insert(identity)
            let prepared = self.prepare(group.text, { [weak self] in
                guard let self = self, self.generation == request, self.isReading,
                      self.playingGroup == identity else { return }
                self.currentSentenceIndex = index
                self.onSentenceChange?(index)
            }, done, { [weak self] in
                guard let self = self, self.generation == request, self.liveGroups.contains(identity) else { return }
                self.stop()
                self.notice = "朗读失败，请检查网络或稍后重试。"
            })
            // 网络组之外再记录正在播放的组身份，忽略预合成及上一组迟到的 started。
            return TTSReadingGroup(handle: prepared, willPlay: { [weak self] in
                guard let self = self, self.generation == request else { return }
                self.playingGroup = identity
            }, disposed: { [weak self] in
                guard let self = self, self.generation == request else { return }
                self.liveGroups.remove(identity)
                if self.playingGroup == identity {
                    self.playingGroup = nil
                    // 组间可能仍在等待下一句音频；空隙里不把上一句标成正在发声。
                    self.currentSentenceIndex = nil
                    self.onSentenceChange?(nil)
                }
            })
        }, finished: { [weak self] in
            guard let self = self, self.generation == request else { return }
            self.stop()
        }, lookAhead: lookAhead, grouping: .lessonSentence)
        queue = newQueue
        for entry in entries { newQueue.appendSentence(entry.text) }
        newQueue.appendSentence("", final: true)
    }

    func stop() {
        // 身份先失效再释放资源；dispose 同步或异步产生的旧事件都不再能改当前页面。
        generation = UUID()
        let hadReading = isReading || currentSentenceIndex != nil
        let old = queue
        queue = nil
        playingGroup = nil
        liveGroups.removeAll()
        isReading = false
        currentSentenceIndex = nil
        old?.stop()
        if hadReading { onSentenceChange?(nil) }
    }

    func deactivate() {
        capabilityGeneration = UUID()
        provider?.invalidateCapability()
        // 离开页面后同时关闭服务端和本地朗读入口，防止旧页面的迟到回调重新发声。
        localAllowed = false
        isChecking = false
        configured = false
        stop()
    }

    deinit {
        let old = queue
        Task { @MainActor in old?.stop() }
    }
}

/// 用轻量包装器观察队列的播放闸门，不把播放器内部的“准备好了”误当成正在播放。
@MainActor
private final class TTSReadingGroup: TTSPlaybackGroup {
    private let handle: any TTSPlaybackGroup
    private let willPlay: () -> Void
    private let disposed: () -> Void
    private var released = false

    init(handle: any TTSPlaybackGroup, willPlay: @escaping () -> Void, disposed: @escaping () -> Void) {
        self.handle = handle
        self.willPlay = willPlay
        self.disposed = disposed
    }

    func play() {
        guard !released else { return }
        willPlay()
        handle.play()
    }

    func dispose() {
        guard !released else { return }
        released = true
        disposed()
        handle.dispose()
    }
}

/// 页面已经消失时，工厂仍需返回满足协议的句柄；空句柄不会启动网络或声音。
@MainActor
private final class TTSDiscardedGroup: TTSPlaybackGroup {
    func play() {}
    func dispose() {}
}

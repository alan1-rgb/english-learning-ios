import Combine
import Foundation

/// 半屏跟读自己的“听原句”通道。这里只接收课文快照，不持有 LessonModel，
/// 因此不会提交正文进度，也不会修改正文的选句、高亮、滚动位置或循环偏好。
/// 调用方必须先停止录音及录音回放，再调用 play；开始录音、切句和关闭时调用 stop。
@MainActor
final class LessonSpeakingReferenceModel: ObservableObject {
    @Published private(set) var message: String?
    @Published private(set) var isLoading = false

    // 每个半屏实例创建自己的播放器；没有把正文播放器传进来的入口。
    // 对外保留可观察的子模型，便于测试真实的定位和结束事件；页面通过 play/stop 控制播放。
    let audio = LessonAudioPlayer()
    let reading: TTSReadingModel
    private let lesson: LessonDetail
    private let service: LessonsService
    private var observations: Set<AnyCancellable> = []

    /// nil 媒体是有效的查询结果；用枚举区分“尚未查询”和“确定没有媒体”。
    private enum MediaState {
        case unknown
        case missing
        case available(LessonMedia)
    }
    private var mediaState: MediaState = .unknown
    private var loadTask: Task<Void, Error>?
    // 播放代次只控制是否发声；资源代次控制缓存是否仍属于当前生命周期。
    // stop 不取消缓存加载，因此用户停播后再点另一句无需重复下载。
    private var playbackGeneration = UUID()
    private var resourceGeneration = UUID()
    private var acceptsPlaybackEvents = false

    init(lesson: LessonDetail, service: LessonsService, reading: TTSReadingModel? = nil) {
        self.lesson = lesson
        self.service = service
        // 可选参数仅用于测试注入无扬声器的 TTS；正常页面省略它即可。
        self.reading = reading ?? TTSReadingModel(service: service.ttsService)
        audio.$errorMessage.compactMap { $0 }.sink { [weak self] value in
            guard let self = self else { return }
            // 解码失败后允许下一次点击重新下载；已查询成功的媒体身份仍可复用。
            self.loadTask = nil
            if self.acceptsPlaybackEvents { self.message = value }
        }.store(in: &observations)
        self.reading.$notice.compactMap { $0 }.sink { [weak self] value in
            guard let self = self, self.acceptsPlaybackEvents else { return }
            self.message = value
        }.store(in: &observations)
    }

    /// 每次点击只播放目标句一次。连续点击时共享同一个加载任务，但只有最后一次点击能开播。
    func play(_ target: SpeakingTarget) async {
        stop()
        message = nil
        // 版本、索引和原文必须全部属于初始化时的快照，防止旧草稿误播新版同一行。
        guard target.contentVersion == lesson.version,
              lesson.sentences.indices.contains(target.sentenceIndex),
              lesson.sentences[target.sentenceIndex].text == target.text,
              !target.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            message = "原句已变化或不可用，请重新选择句子。"
            return
        }
        let request = playbackGeneration
        let resources = resourceGeneration
        acceptsPlaybackEvents = true
        isLoading = true
        defer { if playbackGeneration == request { isLoading = false } }
        do {
            if loadTask == nil {
                // 任务不继承某一次点击的取消状态；切句可以继续等待同一份媒体缓存。
                // prepareSource 的每个挂起点都检查资源代次，退出清理后不能重新安装旧文件。
                loadTask = Task { [weak self] in
                    guard let self = self else { throw CancellationError() }
                    try await self.prepareSource(resources: resources)
                }
            }
            try await loadTask?.value
            try Task.checkCancellation()
            guard playbackGeneration == request, resourceGeneration == resources else { return }
            switch mediaState {
            case .available:
                let sentence = lesson.sentences[target.sentenceIndex]
                guard let range = LessonAudioRange(sentence: sentence)?.clamped(to: audio.durationMs) else {
                    message = "本句没有可用的音频时间轴，暂时无法播放原句。"
                    return
                }
                // 私有用途始终为不循环。显式句末交给 AVPlayerItem，避免等待 UI 定时回调
                // 才停播而漏出下一句；每次重听都从本句开头重新定位。
                while audio.loopMode != .off { audio.cycleLoopMode() }
                audio.seek(to: range.startMs, play: true, endMs: range.endMs)
            case .missing:
                // 能力失败可以显式重试，但已确认“无媒体”的结果无需再次查询。
                if !reading.configured { await reading.refreshCapability() }
                try Task.checkCancellation()
                guard playbackGeneration == request, resourceGeneration == resources else { return }
                guard reading.configured else {
                    message = reading.notice ?? "朗读服务暂不可用，请稍后重试。"
                    return
                }
                // 只传一项且关闭预读，绝不把整篇或下一句放入 TTS 队列。
                reading.read(sentences: [(index: target.sentenceIndex, text: target.text)], lookAhead: false)
            case .unknown:
                throw APIError.invalidResponse
            }
        } catch {
            guard playbackGeneration == request, resourceGeneration == resources else { return }
            if Task.isCancelled || error is CancellationError {
                stop()
                return
            }
            // 查询或下载失败均是错误，不能把网络失败解释成“无媒体”而偷偷改用 TTS。
            loadTask = nil
            audio.reset()
            message = "原句音频加载失败，请重试。"
        }
    }

    /// 停止发声和所有尚未兑现的开播意图，但保留已经下载的媒体供再次点击使用。
    func stop() {
        playbackGeneration = UUID()
        acceptsPlaybackEvents = false
        isLoading = false
        audio.pause()
        // deactivate 同时使在途 TTS 能力查询失效，避免停止后迟到的状态覆盖下一次查询。
        // 它不影响媒体缓存；下次 TTS 播放会重新确认服务能力。
        reading.deactivate()
    }

    /// 页面彻底退出或丢弃模型时可显式释放缓存；重新调用 play 会开启全新加载周期。
    func deactivate() {
        stop()
        resourceGeneration = UUID()
        loadTask?.cancel()
        loadTask = nil
        mediaState = .unknown
        audio.reset()
        message = nil
    }

    private func prepareSource(resources: UUID) async throws {
        do {
            var offlinePreparedFile: LessonAudioPreparedFile?
            var capturedWriteToken: OfflineCacheWriteToken?

            if case .unknown = mediaState {
                // 先确认媒体元数据并立即写入 mediaState：即使后续下载阶段失败，重试仍能复用 mediaId，不重查 `/media`。
                let metadata = try await service.resolveLessonMediaMetadata(lessonId: lesson.id)
                do {
                    try validateResources(resources)
                } catch {
                    if case .offline(_, let file) = metadata {
                        file.releaseByOwnership()
                    }
                    throw error
                }
                switch metadata {
                case .none:
                    mediaState = .missing
                case .online(let media, let token):
                    mediaState = .available(media)
                    capturedWriteToken = token
                case .offline(let media, let file):
                    mediaState = .available(media)
                    offlinePreparedFile = file
                }
            }

            guard case .available(let resolvedMedia) = mediaState else { return }

            let source: LessonAudioSource
            let isOfflineFallback: Bool
            if let offlinePreparedFile {
                source = .preparedFile(offlinePreparedFile)
                isOfflineFallback = true
            } else {
                // 在线优先命中 O1 缓存（零下载流量、`.borrowedCached` + pin），未命中则流式边下边播并在收完后写穿 O1。
                let preparedSource = try await service.prepareLessonAudioSource(
                    for: resolvedMedia,
                    lessonId: lesson.id,
                    lessonTitle: lesson.title,
                    contentVersion: lesson.version,
                    capturedToken: capturedWriteToken
                )
                do {
                    try validateResources(resources)
                } catch {
                    preparedSource.releaseByOwnership()
                    throw error
                }
                source = preparedSource
                isOfflineFallback = false
            }

            // 关键约束：缓存准备永远不携带自动播放意图。stop 即使发生在 prepare 的 await
            // 期间，后续就绪回调也只能停在 0；真正的单句开播必须经过 play 的代次校验。
            do {
                try await audio.prepare(source: source, positionMs: 0, playWhenReady: false)
                if case .streaming(let handle) = source {
                    await handle.waitForCacheCommitIfFullyDownloaded()
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // 坏音频缓存自愈闭环：`.borrowedCached` 解码失败时自动清理损坏条目并在联网时流式重下一次。
                guard source.isBorrowedCachedFile else {
                    throw error
                }
                audio.reset()
                await service.invalidateCachedLessonAudio(lessonId: lesson.id, mediaId: resolvedMedia.id)
                guard !isOfflineFallback else {
                    // 离线回落音频本身已损坏并清理：重置 mediaState，确保用户联网重试时重新查询真实服务端媒体。
                    mediaState = .unknown
                    throw error
                }
                try validateResources(resources)
                let healedSource = try await service.prepareLessonAudioSource(
                    for: resolvedMedia,
                    lessonId: lesson.id,
                    lessonTitle: lesson.title,
                    contentVersion: lesson.version,
                    bypassCache: true
                )
                do {
                    try validateResources(resources)
                } catch {
                    healedSource.releaseByOwnership()
                    throw error
                }
                try await audio.prepare(source: healedSource, positionMs: 0, playWhenReady: false)
                if case .streaming(let handle) = healedSource {
                    await handle.waitForCacheCommitIfFullyDownloaded()
                }
            }
            try validateResources(resources)
        } catch {
            if resourceGeneration == resources {
                audio.reset()
                // 即使原点击已被 stop 撤销，失败的加载也不能永久留在缓存里阻止重试。
                loadTask = nil
            }
            throw error
        }
    }

    private func validateResources(_ resources: UUID) throws {
        try Task.checkCancellation()
        guard resourceGeneration == resources else { throw CancellationError() }
    }

    deinit {
        // 播放器自己的析构负责停声并按所有权清理接管的音源；这里取消仍未完成的网络任务。
        loadTask?.cancel()
    }
}

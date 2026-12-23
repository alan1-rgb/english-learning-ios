import Combine
import Foundation

/// 听写拥有独立的播放生命周期，但仍复用课文播放器和 2.4 的 TTS 队列。
/// 查询媒体失败与“确实没有媒体”是两种状态，只有后者才允许用 TTS。
@MainActor
final class DictationPlaybackModel: ObservableObject {
    @Published private(set) var isLoading = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var media: LessonMedia?
    @Published private(set) var errorMessage: String?
    let audio = LessonAudioPlayer()
    let reading: TTSReadingModel
    private let lesson: LessonDetail
    private let service: LessonsService
    private var generation = UUID()
    private var observations: Set<AnyCancellable> = []

    init(lesson: LessonDetail, service: LessonsService, reading: TTSReadingModel? = nil) {
        self.lesson = lesson
        self.service = service
        // 测试可注入无扬声器的队列工厂，生产仍使用相同的 2.4 朗读实现。
        self.reading = reading ?? TTSReadingModel(service: service.ttsService)
        // 子对象的通知必须向外转发，页面按钮才会跟随播放器就绪和 TTS 状态更新。
        audio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observations)
        self.reading.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observations)
        audio.onWillPlay = { [weak self] in self?.reading.stop() }
    }

    func load() async {
        guard !isLoading else { return }
        CrashLogStore.shared.recordBreadcrumb("dictation:load")
        generation = UUID()
        let request = generation
        isLoading = true
        hasLoaded = false
        errorMessage = nil
        stop()
        audio.reset()
        defer { if generation == request { isLoading = false } }
        do {
            // 统一复用 O2 课文音频解析：命中本地缓存时零下载流量秒开并持 `.borrowedCached` 所有权；
            // 未命中时下载写穿 O1，断网时仅在网络错误下回落本地缓存，绝不误退回 TTS。
            let resolution = try await service.resolveLessonMedia(
                lessonId: lesson.id,
                lessonTitle: lesson.title,
                contentVersion: lesson.version
            )
            try Task.checkCancellation()
            guard generation == request else {
                if case .ready(_, let file, _) = resolution {
                    file.releaseByOwnership()
                }
                return
            }
            switch resolution {
            case .none:
                self.media = nil
                await reading.refreshCapability()
            case .ready(let media, let preparedFile, let isOfflineFallback):
                self.media = media
                do {
                    try await audio.prepare(file: preparedFile, positionMs: 0)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // 坏音频缓存自愈闭环：`.borrowedCached` 解码失败时清理损坏条目，联网状态下重试下载一次。
                    guard preparedFile.ownership == .borrowedCached else {
                        throw error
                    }
                    audio.reset()
                    await service.invalidateCachedLessonAudio(lessonId: lesson.id, mediaId: media.id)
                    guard !isOfflineFallback else {
                        throw error
                    }
                    try Task.checkCancellation()
                    guard generation == request else { return }
                    let healedFile = try await service.prepareLessonAudio(
                        for: media,
                        lessonId: lesson.id,
                        lessonTitle: lesson.title,
                        contentVersion: lesson.version,
                        bypassCache: true
                    )
                    guard generation == request, !Task.isCancelled else {
                        healedFile.releaseByOwnership()
                        return
                    }
                    try await audio.prepare(file: healedFile, positionMs: 0)
                }
            }
            try Task.checkCancellation()
            guard generation == request else { return }
            hasLoaded = true
        } catch is CancellationError {
            if generation == request { audio.reset() }
        } catch {
            guard generation == request else { return }
            audio.reset()
            errorMessage = "听写音频加载失败，请重试。"
        }
    }

    func canPlay(_ sentence: LessonSentence) -> Bool {
        guard hasLoaded, !isLoading, errorMessage == nil else { return false }
        if media != nil {
            return audio.isReady && DictationMediaRange(sentence: sentence, durationMs: audio.durationMs) != nil
        }
        return reading.configured
    }

    func play(index: Int) {
        guard lesson.sentences.indices.contains(index) else { return }
        let sentence = lesson.sentences[index]
        guard canPlay(sentence) else { return }
        stop()
        if media != nil, let range = DictationMediaRange(sentence: sentence, durationMs: audio.durationMs) {
            // 只播放字幕与实际文件交集的半开区间；每次重播都从句首重新定位。
            audio.seek(to: range.startMs, play: true, endMs: range.endMs)
        } else {
            // 只把当前句交给队列，不预读下一句，避免听写时提前听到其他题目。
            reading.read(sentences: [(index: index, text: sentence.text)], lookAhead: false)
        }
    }

    func stop() {
        reading.stop()
        audio.pause()
    }

    func deactivate() {
        // 先使在途加载失效，旧下载或能力查询不能在返回课文后恢复声音。
        generation = UUID()
        isLoading = false
        hasLoaded = false
        reading.deactivate()
        audio.reset()
    }
}

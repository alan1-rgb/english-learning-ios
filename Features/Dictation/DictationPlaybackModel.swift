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
            let media = try await service.media(lessonId: lesson.id)
            try Task.checkCancellation()
            guard generation == request else { return }
            self.media = media
            if let media = media {
                guard media.lessonId == lesson.id else { throw APIError.invalidResponse }
                // 复用课文音频解析入口：若课文页已缓存本首音频则直接命中本地只读文件，零网络下载秒开；
                // 未命中时走流式边下边播，下载完成后原子提交当前账号缓存。
                let source = try service.prepareAudioSource(media: media)
                // 准备期间可能已经离页；未交给播放器管理的流式句柄需要立即取消并清理临时文件。
                guard generation == request, !Task.isCancelled else {
                    if case .streaming(let handle) = source { handle.cancel() }
                    return
                }
                try await audio.prepare(source: source, positionMs: 0)
            } else {
                await reading.refreshCapability()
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

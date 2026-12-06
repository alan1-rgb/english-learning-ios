import Foundation
import Combine

/// 阅读进度与音频状态分开：没有音频也能选择句子、恢复阅读位置并保存。
@MainActor
final class LessonModel: ObservableObject {
    @Published private(set) var lesson: LessonDetail?
    @Published private(set) var media: LessonMedia?
    @Published private(set) var isLoading = false
    @Published private(set) var isLoadingAudio = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var audioErrorMessage: String?
    @Published private(set) var currentSentenceIndex = 0
    @Published private(set) var highlightedSentenceIndex: Int?
    @Published private(set) var positionMs = 0
    @Published private(set) var completed = false
    @Published private(set) var isActive = false

    let audio = LessonAudioPlayer()
    let lessonId: String
    private let service: LessonsService
    private let saver: LessonProgressSaver
    // 页面退出后即使下载已经返回，也不能安装播放器或触发自动定位。
    private var audioTask: Task<Void, Never>?
    private var audioGeneration = UUID()
    private var playWhenAudioReady = false

    init(lessonId: String, service: LessonsService) {
        self.lessonId = lessonId
        self.service = service
        saver = service.progressSaver(lessonId: lessonId)
        audio.onPositionChange = { [weak self] milliseconds in
            self?.updatePlaybackPosition(milliseconds)
        }
    }

    func activate() async {
        isActive = true
        if lesson == nil { await load() }
        if lesson != nil, isActive {
            startAudioLoading()
            // 等待的是异步网络任务，不会阻塞主线程；调用方可以确定本轮媒体查询已结束。
            if let audioTask = audioTask { await audioTask.value }
        }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            // 返回目录后立刻重进，先等上一次退出保存，再读取服务器的恢复位置。
            await saver.flush()
            try Task.checkCancellation()
            let lesson = try await service.lesson(id: lessonId)
            try Task.checkCancellation()
            guard isActive else { return }
            self.lesson = lesson
            saver.prepare(contentVersion: lesson.version)
            let progress = lesson.restoredProgress
            currentSentenceIndex = progress.sentenceIndex
            positionMs = progress.positionMs
            completed = progress.completed
            highlightedSentenceIndex = lesson.sentences.isEmpty ? nil : currentSentenceIndex
        } catch is CancellationError {
            // 离开页面不弹错误；保留为空，下次进入重新获取。
        } catch {
            errorMessage = "课文加载失败，请重试。"
        }
    }

    func retry() async {
        await load()
        if lesson != nil, isActive { startAudioLoading() }
    }

    func retryAudio() {
        guard isActive else { return }
        startAudioLoading()
    }

    func selectSentence(_ index: Int) {
        guard isActive, let lesson = lesson, lesson.sentences.indices.contains(index) else { return }
        let sentence = lesson.sentences[index]
        currentSentenceIndex = index
        highlightedSentenceIndex = index
        if sentence.hasTiming, let start = sentence.startMs {
            // 下载和 AVPlayer 准备阶段都接受最新目标；若最终无媒体，只保存阅读位置。
            positionMs = start
            playWhenAudioReady = true
            audio.seek(to: start, play: true)
        }
        scheduleProgress()
    }

    func seek(to milliseconds: Int) {
        guard isActive, audio.isReady else { return }
        audio.seek(to: milliseconds, play: audio.isPlaying)
    }

    func updatePlaybackPosition(_ milliseconds: Int) {
        guard isActive, let lesson = lesson else { return }
        positionMs = min(max(0, milliseconds), LessonProgress.maximumPositionMs)
        let index = LessonTimeline.sentenceIndex(at: positionMs, sentences: lesson.sentences)
        highlightedSentenceIndex = index
        // 音频间隙没有高亮，但保存最近有效句索引；不能把“不在某句内”编码成非法的 -1。
        if let index = index { currentSentenceIndex = index }
        if audio.durationMs > 0, positionMs >= audio.durationMs { completed = true }
        scheduleProgress()
    }

    /// 切 Tab、返回目录或进入后台都会暂停并补存。调用同步完成暂停，网络任务在后台独立执行。
    func deactivate() {
        guard isActive else { return }
        // 先采样暂停时的精确位置，再关闭回调接收，避免退出仅保存上一次 250ms tick 的旧值。
        audio.pause()
        isActive = false
        playWhenAudioReady = false
        audioGeneration = UUID()
        audioTask?.cancel()
        audioTask = nil
        isLoadingAudio = false
        audio.reset()
        scheduleProgress()
        Task { [saver] in await saver.flush() }
    }

    /// 场景暂时失活只暂停和保存；不销毁文件，也不在重新前台时自动播放。
    func suspend() {
        playWhenAudioReady = false
        audio.pause()
        scheduleProgress()
        Task { [saver] in await saver.flush() }
    }

    private func startAudioLoading() {
        guard !isLoadingAudio, !audio.isReady else { return }
        audioGeneration = UUID()
        let generation = audioGeneration
        isLoadingAudio = true
        audioErrorMessage = nil
        audioTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                if self.audioGeneration == generation {
                    self.isLoadingAudio = false
                    self.audioTask = nil
                }
            }
            do {
                let media = try await self.service.media(lessonId: self.lessonId)
                try Task.checkCancellation()
                guard self.audioGeneration == generation, self.isActive else { return }
                guard let media = media else {
                    self.media = nil
                    return
                }
                guard media.lessonId == self.lessonId else { throw APIError.invalidResponse }
                self.media = media
                let fileURL = try await self.service.downloadMedia(id: media.id)
                // 下载任务与页面生命周期可能交错；不交给播放器的文件也必须删除。
                guard !Task.isCancelled, self.audioGeneration == generation, self.isActive else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                try await self.audio.prepare(
                    fileURL: fileURL, positionMs: self.positionMs, playWhenReady: self.playWhenAudioReady
                )
                try Task.checkCancellation()
            } catch is CancellationError {
                if self.audioGeneration == generation { self.audio.reset() }
            } catch {
                guard self.audioGeneration == generation, self.isActive else { return }
                self.audio.reset()
                self.audioErrorMessage = "音频加载失败，请重试。"
            }
        }
    }

    private func scheduleProgress() {
        guard let lesson = lesson, lesson.sentences.indices.contains(currentSentenceIndex) else { return }
        saver.schedule(LessonProgress(
            contentVersion: lesson.version, sentenceIndex: currentSentenceIndex,
            positionMs: positionMs, completed: completed
        ))
    }

    deinit {
        audioTask?.cancel()
    }
}

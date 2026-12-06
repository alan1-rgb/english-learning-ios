import Combine
import Foundation

/// 历史读取与 AI 能力无关。模型不发送消息、不重新生成失败轮次，也不启动流式订阅。
@MainActor
final class ChatHistoryModel: ObservableObject {
    @Published private(set) var conversation: ChatConversationDetail?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var selectedAudioId: String?
    @Published private(set) var isLoadingAudio = false
    @Published private(set) var audioErrorMessage: String?

    let audio = LessonAudioPlayer()
    let conversationId: String
    private let service: ChatService
    private var audioObservation: AnyCancellable?
    private var audioTask: Task<Void, Never>?
    private var audioGeneration = UUID()

    init(conversationId: String, service: ChatService) {
        self.conversationId = conversationId
        self.service = service
        // 复用现有本地文件播放器；把子对象通知转发给历史页，让按钮随播放/暂停即时更新。
        audioObservation = audio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let value = try await service.conversation(id: conversationId)
            try Task.checkCancellation()
            conversation = value
        } catch is CancellationError {
            // 离页造成的取消不覆盖已读历史，也不显示服务端错误。
        } catch {
            errorMessage = "对话历史加载失败，请重试。"
        }
    }

    func toggleAudio(id: String) {
        if selectedAudioId == id, isLoadingAudio { return }
        if selectedAudioId == id, audio.isReady {
            audio.togglePlayback()
            return
        }
        stopAudio()
        selectedAudioId = id
        isLoadingAudio = true
        let generation = audioGeneration
        audioTask = Task { [weak self] in
            guard let self = self else { return }
            defer {
                if self.audioGeneration == generation {
                    self.isLoadingAudio = false
                    self.audioTask = nil
                }
            }
            do {
                let fileURL = try await self.service.downloadAudio(id: id)
                // 下载后离页或改点另一段录音时，必须删除无人接管的临时文件。
                guard !Task.isCancelled, self.audioGeneration == generation else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                try await self.audio.prepare(fileURL: fileURL, positionMs: 0, playWhenReady: true)
            } catch {
                guard self.audioGeneration == generation else { return }
                self.audio.reset()
                if !(error is CancellationError) {
                    self.audioErrorMessage = "录音加载失败，请重试。"
                }
            }
        }
    }

    /// 同一页面最多播放一段；返回列表、切 Tab 或进入后台都取消下载并释放本机临时音频。
    func stopAudio() {
        audioGeneration = UUID()
        audioTask?.cancel()
        audioTask = nil
        audio.reset()
        selectedAudioId = nil
        isLoadingAudio = false
        audioErrorMessage = nil
    }

    deinit { audioTask?.cancel() }
}

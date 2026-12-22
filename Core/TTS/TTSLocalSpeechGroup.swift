import AVFoundation
import NaturalLanguage

/// 每组保留自己的系统合成器，直到真正播完才通知队列。构造不发声，
/// 因此下一组的预取不会提前朗读；停止、离页或切换回复都会立即取消当前话语。
@MainActor
final class TTSLocalSpeechGroup: NSObject, TTSPlaybackGroup, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private let text: String
    private let started: () -> Void
    private let done: () -> Void
    private let failed: () -> Void
    private var disposed = false
    private var requested = false
    private var ownsSession = false

    init(text: String, started: @escaping () -> Void, done: @escaping () -> Void, failed: @escaping () -> Void) {
        self.text = text
        self.started = started
        self.done = done
        self.failed = failed
        super.init()
        synthesizer.delegate = self
        // App 自己管理 .playback 会话，防止系统合成器另选受静音开关影响的会话策略。
        synthesizer.usesApplicationAudioSession = true
    }

    func play() {
        guard !disposed, !requested else { return }
        requested = true
        do {
            // 经由 AudioSessionCoordinator 激活会话，并取消尚未执行的延迟停用任务。
            try AudioSessionCoordinator.shared.activate(category: .playback, mode: .spokenAudio)
            ownsSession = true
            let utterance = AVSpeechUtterance(string: text)
            // 聊天支持中英文回复。根据本组文字选系统语音，不需要访问服务端或下载凭据。
            let language = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? "en"
            utterance.voice = AVSpeechSynthesisVoice(language: language)
                ?? AVSpeechSynthesisVoice(language: "en-US")
            guard utterance.voice != nil else { throw TTSFailure.localAudio }
            synthesizer.speak(utterance)
        } catch {
            dispose()
            failed()
        }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        synthesizer.delegate = nil
        synthesizer.stopSpeaking(at: .immediate)
        if ownsSession {
            // 停用交由后台协调器防抖执行，避免在主线程同步阻塞等待 mediaserverd。
            AudioSessionCoordinator.shared.scheduleDeactivate()
            ownsSession = false
        }
    }

    // AVFoundation 的 delegate 协议不声明 MainActor；先转回主 actor 再修改播放状态。
    // 回调排队期间可能已停止，因此每次都重新检查 disposed，不能让旧声音推进新队列。
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self = self, !self.disposed else { return }
            self.started()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self = self, !self.disposed else { return }
            self.done()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self = self, !self.disposed else { return }
            self.dispose()
            self.failed()
        }
    }
}

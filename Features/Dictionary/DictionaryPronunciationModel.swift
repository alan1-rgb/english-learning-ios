import AVFoundation
import Combine
import Foundation

/// 发音状态与系统播放器分开，测试能精确模拟下载失败、解码失败和播放中断。
/// 每次点击先尝试 W2 真人音频；同一轮最多回落一次 TTS，避免失败后循环请求。
@MainActor
final class DictionaryPronunciationModel: ObservableObject {
    enum Source: Equatable { case recorded, tts }
    typealias Prepare = (DictionaryWord, DictionaryAccent, @escaping () -> Void,
                         @escaping () -> Void, @escaping () -> Void) -> any TTSPlaybackGroup

    @Published private(set) var source: Source?
    @Published private(set) var isBusy = false
    @Published private(set) var isPlaying = false
    @Published private(set) var notice: String?
    private let recorded: Prepare
    private let tts: Prepare
    private var handle: (any TTSPlaybackGroup)?
    private var generation = UUID()
    private let notificationCenter: NotificationCenter
    private var audioObservers: [NSObjectProtocol] = []

    init(recorded: @escaping Prepare, tts: @escaping Prepare, notificationCenter: NotificationCenter = .default) {
        self.recorded = recorded
        self.tts = tts
        self.notificationCenter = notificationCenter
        // 拔出耳机或来电不一定改变 scenePhase，也不保证播放器回调失败。
        // 主动结束这一轮且不回落 TTS，避免系统切到扬声器后突然继续朗读。
        audioObservers.append(notificationCenter.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in self?.stop() }
        })
        audioObservers.append(notificationCenter.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            Task { @MainActor [weak self] in self?.stop() }
        })
    }

    convenience init(service: DictionaryService) {
        self.init(recorded: { word, accent, started, done, failed in
            DictionaryRecordedAudio(download: { try await service.pronunciation(id: word.id, accent: accent) },
                                    started: started, done: done, failed: failed)
        }, tts: { word, _, started, done, failed in
            // 与现有课文/聊天共用服务端 TTS；合成的声音由账号的服务端配置决定。
            TTSService(client: service.client).prepare(text: word.word, started: started, done: done, failed: failed)
        })
    }

    func play(word: DictionaryWord, accent: DictionaryAccent) {
        stop()
        isBusy = true
        start(source: .recorded, word: word, accent: accent, request: generation)
    }

    private func start(source: Source, word: DictionaryWord, accent: DictionaryAccent, request: UUID) {
        self.source = source
        isPlaying = false
        let prepare = source == .recorded ? recorded : tts
        let prepared = prepare(word, accent, { [weak self] in
            guard let self = self, self.generation == request, self.source == source, self.isBusy else { return }
            self.isPlaying = true
        }, { [weak self] in
            guard let self = self, self.generation == request, self.source == source, self.isBusy else { return }
            // 正常播完保留来源说明，按钮恢复可重播；声音结束和网络 EOF 不混为一谈。
            self.isBusy = false
            self.isPlaying = false
            let old = self.handle
            self.handle = nil
            old?.dispose()
        }, { [weak self] in
            guard let self = self, self.generation == request, self.source == source, self.isBusy else { return }
            let old = self.handle
            self.handle = nil
            old?.dispose()
            if source == .recorded {
                self.notice = "真人发音暂不可用，已改用合成朗读。"
                self.start(source: .tts, word: word, accent: accent, request: request)
            } else {
                self.isBusy = false
                self.isPlaying = false
                self.notice = "发音播放失败，请稍后重试。"
            }
        })
        // 工厂允许立即报告失败；若创建过程中已切换来源，不得把旧句柄写回并开始播放。
        guard generation == request, self.source == source, isBusy else { prepared.dispose(); return }
        handle = prepared
        prepared.play()
    }

    func stop() {
        // 先改变身份再 dispose，旧播放器同步触发的完成/失败回调也不会启动回落。
        generation = UUID()
        isBusy = false
        isPlaying = false
        source = nil
        notice = nil
        let old = handle
        handle = nil
        old?.dispose()
    }

    deinit {
        for observer in audioObservers { notificationCenter.removeObserver(observer) }
        let old = handle
        Task { @MainActor in old?.dispose() }
    }
}

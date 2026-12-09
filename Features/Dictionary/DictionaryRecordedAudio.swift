import AVFoundation
import Foundation

/// 短词音频复用现有播放句柄协议；下载、解码、开播或播到一半失败都会通知上层回落。
/// 下载文件只属于这一轮播放，取消、播放结束或页面离开时立即删除，不形成离线缓存。
@MainActor
final class DictionaryRecordedAudio: NSObject, TTSPlaybackGroup, AVAudioPlayerDelegate {
    private var task: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    // 阅读卡片与课文共享 AVAudioSession。混音播放只管理自己的 AVAudioPlayer，
    // 绝不能在结束时 setActive(false)，否则可能把仍在朗读的课文一起停掉。
    private let mixesWithOthers: Bool
    private var player: AVAudioPlayer?
    private var fileURL: URL?
    private var disposed = false
    private var ownsAudioSession = false
    private let download: () async throws -> URL
    private let started: () -> Void
    private let done: () -> Void
    private let failed: () -> Void

    init(download: @escaping () async throws -> URL, started: @escaping () -> Void,
         done: @escaping () -> Void, failed: @escaping () -> Void, mixesWithOthers: Bool = false) {
        self.mixesWithOthers = mixesWithOthers
        self.download = download
        self.started = started
        self.done = done
        self.failed = failed
        super.init()
    }

    func play() {
        guard !disposed, task == nil else { return }
        let download = download
        task = Task { [weak self] in
            do {
                let url = try await download()
                // 下载即使不合作地晚于取消返回，也必须删除它产生的文件。
                guard let self = self, !self.disposed, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.deadline?.cancel()
                self.deadline = nil
                self.fileURL = url
                let player = try AVAudioPlayer(contentsOf: url)
                player.delegate = self
                self.player = player
                // mixWithOthers 保留其他音源；default 不要求系统按 spokenAudio 策略处理其他朗读。
                // 同 App 内并行播放还依赖下方不取得会话停用权，单加混音标志是不够的。
                try AVAudioSession.sharedInstance().setCategory(
                    .playback, mode: self.mixesWithOthers ? .default : .spokenAudio,
                    options: self.mixesWithOthers ? [.mixWithOthers] : []
                )
                try AVAudioSession.sharedInstance().setActive(true)
                self.ownsAudioSession = !self.mixesWithOthers
                guard player.prepareToPlay(), player.play() else { throw APIError.invalidResponse }
                self.started()
            } catch {
                guard let self = self, !self.disposed, !Task.isCancelled else { return }
                // 会话失效与用户取消都不是音频不可用，不能因此替旧账号启动 TTS。
                if error is CancellationError { self.dispose(); return }
                self.dispose()
                self.failed()
            }
        }
        // 词组 TTS 也走这个下载句柄；设置总时限，避免慢流一直占着“正在准备”的状态。
        deadline = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 25_000_000_000) }
            catch { return }
            guard let self = self, !self.disposed else { return }
            self.dispose()
            self.failed()
        }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        task?.cancel()
        task = nil
        deadline?.cancel()
        deadline = nil
        player?.delegate = nil
        player?.stop()
        player = nil
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
        if let fileURL = fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
    }

    // 系统 delegate 不保证主 actor；先切回主 actor 并核对播放器身份，旧回调不能打断新一轮。
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self = self, !self.disposed, self.player === player else { return }
            self.dispose()
            if flag { self.done() } else { self.failed() }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self = self, !self.disposed, self.player === player else { return }
            self.dispose()
            self.failed()
        }
    }

    deinit {
        task?.cancel()
        deadline?.cancel()
        player?.stop()
        if let fileURL = fileURL { try? FileManager.default.removeItem(at: fileURL) }
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

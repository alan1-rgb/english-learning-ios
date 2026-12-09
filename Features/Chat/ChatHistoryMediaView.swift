import ImageIO
import SwiftUI
import UIKit

@MainActor
struct ChatHistoryAudioButton: View {
    let audioId: String
    @ObservedObject var model: ChatHistoryModel
    // 失败气泡变成浅红底，调用方同步指定深色前景，避免错误文字仍白色而难以阅读。
    var foreground: Color = Tokens.Colors.onPrimary

    private var isSelected: Bool { model.selectedAudioId == audioId }
    private var isLoading: Bool { isSelected && model.isLoadingAudio }
    private var isPlaying: Bool { isSelected && model.audio.isPlaying }
    private var errorMessage: String? {
        isSelected ? (model.audioErrorMessage ?? model.audio.errorMessage) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            Button { model.toggleAudio(id: audioId) } label: {
                HStack(spacing: 6) {
                    // 历史接口没有振幅样本，使用静态 waveform 图标表示音频，避免伪造录音波形。
                    Image(systemName: isLoading ? "ellipsis" : (isPlaying ? "pause.fill" : "waveform"))
                        .resizable().scaledToFit()
                        .frame(width: 42, height: 14)
                    Text(model.audioDurationMs[audioId].map { "\(Int(ceil(Double($0) / 1_000)))″" } ?? "—″")
                        .font(.system(size: 11))
                        .monospacedDigit()
                }
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .accessibilityLabel(isLoading ? "正在加载录音" : (isPlaying ? "暂停录音" : "播放录音"))
            .accessibilityIdentifier("chat.audio.\(audioId)")
            .task(id: audioId) { await model.loadAudioDuration(id: audioId) }
            if let message = errorMessage {
                // 音频控件位于用户蓝色气泡内，错误说明也要用 Speaker 的白色前景。
                Text(message).designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(foreground)
            }
        }
    }
}

/// 历史可能包含纯图片轮次，不能因没有正文而留白。媒体仍走 Bearer 鉴权，不使用 AsyncImage 直连。
@MainActor
struct ChatHistoryImageView: View {
    let image: ChatImage
    let service: ChatService
    var localData: Data? = nil
    @State private var showsPreview = false
    @State private var thumbnail: UIImage?
    @State private var loadGeneration = UUID()
    @State private var errorMessage: String?
    @State private var retryCount = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if let thumbnail = thumbnail {
                Button { showsPreview = true } label: {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("用户发送的图片，点击查看大图")
                .sheet(isPresented: $showsPreview) { ChatImagePreviewView(image: thumbnail) }
            } else if let message = errorMessage {
                Label(message, systemImage: "photo")
                Button("重试加载图片") { retryCount += 1 }
            } else {
                ProgressView("正在加载图片…")
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .task(id: retryCount) { await load() }
    }

    private func load() async {
        guard thumbnail == nil else { return }
        // 新发送的气泡立即使用本地预览；历史没有本地数据时才下载，避免上传完又立刻请求同一图片。
        if let localData = localData, let local = UIImage(data: localData) {
            thumbnail = local
            return
        }
        // 快速离页再返回时，旧任务可能还没完成取消。新任务必须立即接管，不能被旧 loading 状态挡住。
        // 用代次判断结果归属；旧任务的成功、失败或清理都不能改写新任务的显示状态。
        let generation = UUID()
        loadGeneration = generation
        errorMessage = nil
        do {
            let url = try await service.downloadImage(id: image.id)
            defer { try? FileManager.default.removeItem(at: url) }
            try Task.checkCancellation()
            guard loadGeneration == generation else { return }
            // 从文件按目标尺寸解码，避免原图尺寸过大时把全部像素一次性放入内存。
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1_024
                  ] as CFDictionary) else { throw APIError.invalidResponse }
            thumbnail = UIImage(cgImage: preview)
        } catch is CancellationError {
            // 离开屏幕时由 SwiftUI 取消下载；临时文件仍由 defer 清理。
        } catch {
            guard loadGeneration == generation, !Task.isCancelled else { return }
            errorMessage = "图片暂时无法加载。"
        }
    }
}

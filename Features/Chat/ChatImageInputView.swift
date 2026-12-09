import PhotosUI
import SwiftUI
import UIKit

/// 图片按钮只打开系统选择菜单；附件、上传状态和错误归属消息区的草稿气泡，不撑高输入栏。
@MainActor
struct ChatImageInputView: View {
    @ObservedObject var model: ChatHistoryModel
    @ObservedObject var camera: ChatCameraModel
    let service: ChatService
    // 图片入口放在输入框旁边；选择器和上传任务仍由这个稳定存在的视图持有。
    @Binding var showsSourceMenu: Bool
    @State private var showsPhotos = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var importTask: Task<Void, Never>?
    @State private var preview: ChatLocalImagePreview?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private var hasContent: Bool {
        camera.isRequestingPermission || camera.message != nil || model.images.isImporting
            || !model.images.items.isEmpty || model.images.message != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if camera.isRequestingPermission { ProgressView("正在请求相机权限…") }
            if let message = camera.message {
                HStack {
                    Text(message)
                    if camera.canOpenSettings {
                        Button("打开设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
            }
            if model.images.isImporting { ProgressView("正在读取图片…") }
            if !model.images.items.isEmpty {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: Tokens.Spacing.sm) {
                        ForEach(model.images.items) { item in
                            ChatImageAttachmentView(item: item, service: service, onPreview: {
                                preview = ChatLocalImagePreview(image: $0)
                            }, onRemove: { model.images.remove(id: item.id) })
                        }
                    }
                }
                Text("图片会先上传保存；点击发送才加入对话。删除仅移除草稿，不会删除服务器文件。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
                if model.images.items.contains(where: { $0.phase == .failed || $0.phase == .queued }) {
                    Button("重试未完成的上传") { Task { await model.images.uploadPending() } }
                        .disabled(model.images.isBusy || model.capabilities?.visionAvailable != true)
                        .accessibilityIdentifier("chat.images.retry")
                }
            }
            if let message = model.images.message {
                Text(message).foregroundStyle(Tokens.Colors.error)
            }
        }
        .padding(hasContent ? 12 : 0)
        .background {
            if hasContent {
                RoundedRectangle(cornerRadius: 18).fill(Tokens.Colors.card)
            }
        }
        .confirmationDialog("添加图片", isPresented: $showsSourceMenu, titleVisibility: .visible) {
            Button("相册") { openPhotos() }
                .disabled(!model.canSelectImages || camera.isRequestingPermission)
                .accessibilityIdentifier("chat.images.photos")
            Button("拍照") {
                guard model.images.remainingCount > 0 else { showLimit(); return }
                model.stopAudio()
                model.reading.stop()
                camera.requestCamera()
            }
            .disabled(!model.canSelectImages || camera.isRequestingPermission)
            .accessibilityIdentifier("chat.images.camera")
            if model.capabilities?.visionAvailable != true {
                Button("重新检查看图服务") { Task { await model.refreshCapabilities() } }
                    .disabled(model.isCheckingCapabilities)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.capabilities?.visionAvailable == true
                 ? "已选 \(model.images.items.count)/5 张，选择后可预览，再手动发送。"
                 : "看图服务暂不可用，仍可发送文字。")
        }
        // 系统选择器限制本次剩余额度；模型还会独立校验累计数量，防止连续选图绕过限制。
        .photosPicker(isPresented: $showsPhotos, selection: $selection,
                      maxSelectionCount: max(1, model.images.remainingCount), selectionBehavior: .ordered,
                      matching: .images, preferredItemEncoding: .current)
        .onChange(of: selection) { items in
            guard !items.isEmpty else { return }
            selection = []
            importTask = Task {
                let imported = await model.images.importImages(count: items.count) { index in
                    guard let image = try await items[index].loadTransferable(type: ChatPickedImage.self) else {
                        throw APIError.invalidRequest("所选图片无法读取，请重新选择。")
                    }
                    return image.payload
                }
                guard imported, !Task.isCancelled else { return }
                await model.images.uploadPending()
            }
        }
        .fullScreenCover(isPresented: $camera.showsCamera) {
            ChatCameraView(onCancel: { camera.showsCamera = false }) { image in
                camera.showsCamera = false
                importTask = Task {
                    let imported = await model.images.importImages(count: 1) { _ in try ChatImagePayload.make(image: image) }
                    guard imported, !Task.isCancelled else { return }
                    await model.images.uploadPending()
                }
            }
            .ignoresSafeArea()
        }
        .sheet(item: $preview) { value in ChatImagePreviewView(image: value.image) }
        .onChange(of: scenePhase) { phase in
            // 退后台不一定触发 onDisappear；除了让模型代次失效，还要取消实际的相册/iCloud 读取任务。
            if phase == .background { importTask?.cancel(); importTask = nil }
        }
        .onDisappear {
            // 全屏相机临时盖住聊天不等于用户离页；真正离页才取消读取，已导入图片由模型保留。
            if !camera.showsCamera { importTask?.cancel(); importTask = nil }
        }
    }

    private func openPhotos() {
        guard model.images.remainingCount > 0 else { showLimit(); return }
        model.stopAudio()
        model.reading.stop()
        showsPhotos = true
    }

    private func showLimit() {
        model.images.message = "每轮最多选择 5 张图片，请先删除一张再添加。"
    }

}

/// 单张缩略图拥有自己的解码缓存，上传进度刷新只更新文字，不重复解码五张 JPEG。
@MainActor
private struct ChatImageAttachmentView: View {
    let item: ChatImageAttachment
    let service: ChatService
    let onPreview: (UIImage) -> Void
    let onRemove: () -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            if let image = thumbnail {
                Button { onPreview(image) } label: {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 88, height: 88).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览待发送图片")
            } else if let reference = item.reference {
                // 历史重发无需重传图片；沿用历史图片组件鉴权下载、缩略图和放大预览。
                ChatHistoryImageView(image: reference, service: service)
                    .frame(width: 88, height: 88).clipped()
            }
            switch item.phase {
            case .queued: Text("等待上传")
            case .uploading:
                ProgressView(value: item.progress)
                Text(item.progress < 1 ? "上传 \(Int(item.progress * 100))%" : "等待服务器确认…")
            case .uploaded: Label("已上传", systemImage: "checkmark.circle")
            case .failed: Text("上传失败").foregroundStyle(Tokens.Colors.error)
            }
            if let error = item.errorMessage {
                Text(error).lineLimit(3).help(error)
            }
            Button("删除", role: .destructive, action: onRemove)
                .frame(minHeight: 44)
                .accessibilityLabel("删除这张待发送图片")
        }
        .frame(width: 100, alignment: .leading)
        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
        .task(id: item.id) {
            thumbnail = item.payload.data.isEmpty ? nil : UIImage(data: item.payload.data)
        }
    }
}

/// UIImage 不提供 SwiftUI 的 Identifiable，使用一次性包装值控制预览 sheet 的身份。
struct ChatLocalImagePreview: Identifiable {
    let id = UUID()
    let image: UIImage
}

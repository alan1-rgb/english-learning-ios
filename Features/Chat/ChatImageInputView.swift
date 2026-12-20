import PhotosUI
import SwiftUI
import UIKit

/// 聊天图片附件待发区与系统选图/相机宿主。
/// 本视图放在消息滚动区底部，短对话时吸底贴近输入框，长对话时随消息一起滚动；
/// 即使当前没有图片，也保持视图挂载，避免滚动历史卸载正在打开的相册或相机。
@MainActor
struct ChatImageInputView: View {
    @ObservedObject var model: ChatHistoryModel
    @ObservedObject var camera: ChatCameraModel
    let service: ChatService
    // 图片入口按钮放在底部输入栏；选择器和上传任务仍由这个常驻视图持有。
    @Binding var showsSourceMenu: Bool
    @State private var showsPhotos = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var importTask: Task<Void, Never>?
    @State private var preview: ChatLocalImagePreview?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    /// 是否存在需要展示在待发卡片中的内容（供外层决定是否将待发区吸底）。
    static func hasVisibleContent(model: ChatHistoryModel, camera: ChatCameraModel) -> Bool {
        camera.isRequestingPermission || camera.message != nil || model.images.isImporting
            || !model.images.items.isEmpty || model.images.message != nil
    }

    private var hasContent: Bool {
        Self.hasVisibleContent(model: model, camera: camera)
    }

    /// 汇总单张图片的上传错误，统一显示在卡片底部，不撑高横向 80×80 缩略图行。
    private var itemErrorSummary: String? {
        model.images.items.compactMap(\.errorMessage).first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if camera.isRequestingPermission {
                ProgressView("正在请求相机权限…")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
            if let message = camera.message {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(message)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                    if camera.canOpenSettings {
                        Button("打开设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    }
                }
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
            if model.images.isImporting {
                ProgressView("正在读取图片…")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
            if !model.images.items.isEmpty {
                // 顶部计数与重试栏：对齐原型 `待发送图片 · N / 5`。
                HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
                    Text("待发送图片 · \(model.images.items.count) / 5")
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
                    Spacer(minLength: Tokens.Spacing.xs)
                    if model.images.items.contains(where: { $0.phase == .failed || $0.phase == .queued }) {
                        Button("重试未完成的上传") { Task { await model.images.uploadPending() } }
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                            .disabled(model.images.isBusy || model.capabilities?.visionAvailable != true)
                            .accessibilityIdentifier("chat.images.retry")
                    }
                }

                // 单行横向滚动缩略图：每张 80×80 圆角 12pt，右上角悬浮圆形 `×` 移除角标。
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: ChatCompactLayout.photoGridSpacing) {
                        ForEach(model.images.items) { item in
                            ChatImageAttachmentView(item: item, service: service, onPreview: {
                                preview = ChatLocalImagePreview(image: $0)
                            }, onRemove: {
                                model.images.remove(id: item.id)
                            })
                        }
                    }
                    // 顶部和右侧留出 11pt 空间，防止外探的圆形删除角标被滚动容器边缘裁切。
                    .padding(.top, 11)
                    .padding(.trailing, 11)
                }
            }
            if let message = model.images.message ?? itemErrorSummary {
                Text(message)
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .foregroundStyle(Tokens.Colors.error)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(hasContent ? 12 : 0)
        .background {
            if hasContent {
                RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)
                    .fill(Tokens.Colors.card)
            }
        }
        // 只保留真实相册、拍照与看图服务重试，不添加示例图演示入口。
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
                 ? "已选 \(model.images.items.count) / 5 张，选择后可预览，点击发送才会加入对话。"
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

/// 单张 80×80 待发图片缩略图：拥有独立解码缓存，上传进度刷新不会重复解码五张 JPEG。
/// 上传进度与失败状态紧凑叠加在缩略图底部，右上角提供 44×44 命中区的圆形 `×` 移除角标。
@MainActor
private struct ChatImageAttachmentView: View {
    let item: ChatImageAttachment
    let service: ChatService
    let onPreview: (UIImage) -> Void
    let onRemove: () -> Void
    @State private var thumbnail: UIImage?

    /// 浅色和深色模式下都保持深底衬白字（取 Speaker 主文字色在浅色模式下的 #131313）。
    private static let darkBadgeFill = Color(uiColor: UIColor(Tokens.Colors.textPrimary)
        .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))).opacity(0.86)

    var body: some View {
        let thumbSize = ChatCompactLayout.photoThumbSize
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous)

        ZStack {
            if let image = thumbnail {
                Button { onPreview(image) } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: thumbSize, height: thumbSize)
                        .clipped()
                        .clipShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("预览待发送图片")
            } else if let reference = item.reference {
                // 历史重发无需重传图片；沿用历史图片组件鉴权下载、80×80 缩略图和放大预览。
                ChatHistoryImageView(image: reference, service: service, thumbnailSize: thumbSize)
            } else {
                shape
                    .fill(Tokens.Colors.border)
                    .frame(width: thumbSize, height: thumbSize)
            }
        }
        .overlay(alignment: .bottom) {
            statusOverlay
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        .overlay(alignment: .topTrailing) {
            // 视觉角标为 22×22 深底白描边圆形叉号，外层包 44×44 触摸区域方便手指准确点击。
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Tokens.Colors.onPrimary)
                    .frame(width: 22, height: 22)
                    .background(Self.darkBadgeFill, in: Circle())
                    .overlay {
                        Circle().strokeBorder(Tokens.Colors.onPrimary, lineWidth: 2)
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 11, y: -11)
            .accessibilityLabel("删除这张待发送图片")
        }
        .task(id: item.id) {
            thumbnail = item.payload.data.isEmpty ? nil : UIImage(data: item.payload.data)
        }
    }

    /// 紧凑的上传状态覆盖条，叠放在缩略图底部，不增加整体卡片高度。
    @ViewBuilder
    private var statusOverlay: some View {
        switch item.phase {
        case .queued:
            Text("等待上传")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Tokens.Colors.onPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
                .background(Self.darkBadgeFill)
        case .uploading:
            VStack(spacing: 2) {
                ProgressView(value: item.progress)
                    .tint(Tokens.Colors.onPrimary)
                Text(item.progress < 1 ? "\(Int(item.progress * 100))%" : "确认中")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Tokens.Colors.onPrimary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity)
            .background(Self.darkBadgeFill)
        case .uploaded:
            EmptyView()
        case .failed:
            Text("上传失败")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Tokens.Colors.onPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 3)
                .background(Tokens.Colors.error.opacity(0.92))
        }
    }
}

/// UIImage 不提供 SwiftUI 的 Identifiable，使用一次性包装值控制预览 sheet 的身份。
struct ChatLocalImagePreview: Identifiable {
    let id = UUID()
    let image: UIImage
}

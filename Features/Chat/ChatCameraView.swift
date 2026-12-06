import AVFoundation
import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 将 UIKit 的系统拍照界面接入 SwiftUI。调用方应先通过 ChatCameraModel 检查设备和权限，
/// 再用 fullScreenCover(isPresented: $model.showsCamera) 展示，避免在无相机设备上创建控制器。
/// 此组件只返回照片，不负责上传、保存到相册，也不会申请麦克风权限。
@MainActor
struct ChatCameraView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    let onCancel: () -> Void
    let onCapture: (UIImage) -> Void

    /// 取消与拍照分别通知调用方；照片回调可用于进入后续预览确认流程。
    init(onCancel: @escaping () -> Void, onCapture: @escaping (UIImage) -> Void) {
        self.onCancel = onCancel
        self.onCapture = onCapture
    }

    /// Coordinator 是 UIKit 代理与 SwiftUI 回调之间的桥梁。
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// 限定为静态图片并关闭编辑；不提供录像入口，因此不需要录音或麦克风权限。
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier]
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    /// SwiftUI 重绘时更新回调，避免代理一直调用首次展示时捕获的旧页面状态。
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {
        context.coordinator.parent = self
    }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var parent: ChatCameraView
        private var hasFinished = false

        /// 持有当前 SwiftUI 包装值，从中取得关闭动作和调用方提供的回调。
        init(parent: ChatCameraView) { self.parent = parent }

        /// 用户点取消时先关闭界面，再通知调用方；重复的系统回调不会重复通知。
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            finish(image: nil)
        }

        /// 系统拍照成功后取原图；异常情况下没有图片时按取消处理，避免页面卡住。
        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            finish(image: info[.originalImage] as? UIImage)
        }

        /// 用统一出口保证一次展示最多交付一次结果，关闭由 SwiftUI 的展示环境处理。
        private func finish(image: UIImage?) {
            guard !hasFinished else { return }
            hasFinished = true
            parent.dismiss()
            if let image = image { parent.onCapture(image) }
            else { parent.onCancel() }
        }
    }
}

/// 相机权限和展示状态统一留在主线程，SwiftUI 可直接观察这些属性。
/// 只使用 AVCaptureDevice 的 .video（相机）权限，不读取 Photos 或请求 .audio 权限。
@MainActor
final class ChatCameraModel: ObservableObject {
    // showsCamera 可写是为了供 fullScreenCover 绑定，系统关闭界面时会将它写回 false。
    @Published var showsCamera = false
    @Published private(set) var isRequestingPermission = false
    @Published private(set) var message: String?
    @Published private(set) var canOpenSettings = false

    private let available: @MainActor () -> Bool
    private let status: @MainActor () -> AVAuthorizationStatus
    private let request: @MainActor () async -> Bool
    private var permissionTask: Task<Void, Never>?
    private var generation = UUID()

    /// 默认闭包调用系统 API；测试可替换三项依赖，不需要真实相机或系统授权弹窗。
    /// 系统回调被 continuation 转成 async，回调在哪个线程执行都可安全恢复等待。
    init(
        available: @escaping @MainActor () -> Bool = {
            UIImagePickerController.isSourceTypeAvailable(.camera)
        },
        status: @escaping @MainActor () -> AVAuthorizationStatus = {
            AVCaptureDevice.authorizationStatus(for: .video)
        },
        request: @escaping @MainActor () async -> Bool = {
            await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .video) { granted in
                    continuation.resume(returning: granted)
                }
            }
        }
    ) {
        self.available = available
        self.status = status
        self.request = request
    }

    /// 在用户点击“拍照”时调用。已有权限会立即展示，首次权限则返回可等待的任务。
    /// 请求中或相机已展示时忽略重复点击；不监听设置返回或前台事件来自动弹出相机。
    @discardableResult
    func requestCamera() -> Task<Void, Never>? {
        guard !isRequestingPermission, !showsCamera else { return nil }
        message = nil
        canOpenSettings = false
        guard available() else {
            message = "当前设备无法使用相机，请选择已有图片。"
            return nil
        }

        switch status() {
        case .authorized:
            showsCamera = true
            return nil
        case .denied:
            showDeniedMessage()
            return nil
        case .restricted:
            showRestrictedMessage()
            return nil
        case .notDetermined:
            break
        @unknown default:
            message = "暂时无法确认相机权限，请稍后重试。"
            return nil
        }

        isRequestingPermission = true
        let attempt = UUID()
        generation = attempt
        let request = self.request
        let task = Task { [weak self] in
            // suspend 可能在任务开始执行前发生，此时连系统授权请求也无需发出。
            guard !Task.isCancelled else { return }
            let granted = await request()
            // 系统权限弹窗不能被 Task.cancel 关闭，所以还必须核对请求标识。
            // 等待时不强持有模型，页面销毁后也不需要为权限回调保留整个对象。
            guard let self = self, self.generation == attempt, !Task.isCancelled else { return }
            self.permissionTask = nil
            self.isRequestingPermission = false
            if granted {
                // 弹窗等待期间设备能力可能变化，展示前再检查一次。
                if self.available() { self.showsCamera = true }
                else { self.message = "当前设备无法使用相机，请选择已有图片。" }
            } else if self.status() == .restricted {
                self.showRestrictedMessage()
            } else {
                self.showDeniedMessage()
            }
        }
        permissionTask = task
        return task
    }

    /// 页面离开或业务流程被中断时调用。使旧结果失效并关闭相机，回来后必须重新点击。
    /// 系统权限弹窗本身仍可能存在，但它的迟到结果不会改变本模型的新状态。
    func suspend() {
        generation = UUID()
        permissionTask?.cancel()
        permissionTask = nil
        isRequestingPermission = false
        showsCamera = false
        message = nil
        canOpenSettings = false
    }

    /// 拒绝权限时可以引导到应用设置；这里只提供按钮状态，实际打开设置由页面负责。
    private func showDeniedMessage() {
        message = "相机权限未开启，请在系统设置中允许访问相机。"
        canOpenSettings = true
    }

    /// 受限常由家长控制或设备管理造成，普通应用设置无法解除，因此不展示设置按钮。
    private func showRestrictedMessage() {
        message = "相机访问受到系统限制，请检查屏幕使用时间或设备管理设置。"
        canOpenSettings = false
    }
}

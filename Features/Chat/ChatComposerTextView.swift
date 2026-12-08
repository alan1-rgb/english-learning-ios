import SwiftUI
import UIKit

/// SwiftUI 持有消息和焦点状态，UITextView 负责系统键盘、中文组词以及原生编辑菜单。
/// 外层继续使用 speakerInputStyle(label: "消息")；这里不重复添加边框、背景或留白。
@MainActor
struct ChatComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let onPasteImages: ([UIImage]) -> Void
    @Environment(\.isEnabled) private var isEnabled
    // 与 DesignFont 使用相同的缩放方式。SwiftUI 的 .font 不会自动变成 UITextView.font，
    // 所以必须把按 Dynamic Type 缩放后的 Speaker 字号明确交给 UIKit。
    @ScaledMetric(relativeTo: .body) private var fontSize = Tokens.Typography.bodyTextLarge.size

    init(text: Binding<String>, isFocused: Binding<Bool>, onPasteImages: @escaping ([UIImage]) -> Void) {
        _text = text
        _isFocused = isFocused
        self.onPasteImages = onPasteImages
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> ComposerTextView {
        let view = ComposerTextView()
        view.delegate = context.coordinator
        // makeUIView 时控件可能还没加入窗口；加入后再重试，支持页面初次出现就请求焦点。
        view.onMoveToWindow = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.scheduleFocusUpdate(for: view)
        }
        return view
    }

    func updateUIView(_ uiView: ComposerTextView, context: Context) {
        context.coordinator.apply(
            self, to: uiView, font: .systemFont(ofSize: fontSize), isEnabled: isEnabled
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ComposerTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        // iOS 16 的测量接口直接返回高度，不通过 @State 回传高度，避免布局期间发布状态。
        return uiView.composerSize(for: width)
    }

    static func dismantleUIView(_ uiView: ComposerTextView, coordinator: Coordinator) {
        // 清理后不让队列中尚未执行的焦点任务重新弹出键盘，也不回写已离开的页面。
        coordinator.isActive = false
        uiView.delegate = nil
        uiView.onMoveToWindow = nil
        uiView.onPasteImages = nil
        uiView.resignFirstResponder()
    }

    // UIKit delegate 与 SwiftUI Binding 都在主线程更新，显式标注便于编译器检查调用边界。
    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        private var parent: ChatComposerTextView
        private var isApplyingUpdate = false
        private var focusUpdateScheduled = false
        fileprivate var isActive = true

        init(parent: ChatComposerTextView) { self.parent = parent }

        func apply(_ parent: ChatComposerTextView, to view: ComposerTextView, font: UIFont, isEnabled: Bool = true) {
            self.parent = parent
            isApplyingUpdate = true
            defer { isApplyingUpdate = false }
            view.isEditable = isEnabled
            view.isSelectable = isEnabled
            if view.font != font { view.font = font }
            view.onPasteImages = { [weak self] images in self?.parent.onPasteImages(images) }
            // markedTextRange 表示输入法还在组词，例如中文拼音尚未选择候选字。
            // 此时回填 SwiftUI 的旧正文会打断组词；内容相同时也不赋值，以免光标跳到末尾。
            if view.markedTextRange == nil, view.text != parent.text {
                view.text = parent.text
                view.invalidateIntrinsicContentSize()
            }
            scheduleFocusUpdate(for: view)
        }

        func textViewDidChange(_ textView: UITextView) {
            textView.invalidateIntrinsicContentSize()
            // 组词期间让 UIKit 保管临时文字，选字完成后才向 SwiftUI 提交正文。
            guard isActive, !isApplyingUpdate, textView.markedTextRange == nil else { return }
            let value = textView.text ?? ""
            if parent.text != value { parent.text = value }
        }

        func textViewDidBeginEditing(_ textView: UITextView) { publishFocus(true, from: textView) }
        func textViewDidEndEditing(_ textView: UITextView) { publishFocus(false, from: textView) }

        fileprivate func scheduleFocusUpdate(for view: ComposerTextView) {
            guard isActive, !focusUpdateScheduled else { return }
            focusUpdateScheduled = true
            // become/resignFirstResponder 会触发 delegate。推迟到本次 updateUIView 结束，
            // 避免 delegate 在 SwiftUI 正在更新视图时写 Binding，引发同步发布警告。
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self else { return }
                self.focusUpdateScheduled = false
                guard self.isActive, let view, view.window != nil else { return }
                // 读取最新绑定，而不是排队时的快照，编辑重发将焦点改为 true 时也能生效。
                if self.parent.isFocused && view.isEditable {
                    if !view.isFirstResponder { view.becomeFirstResponder() }
                } else if view.isFirstResponder {
                    view.resignFirstResponder()
                }
            }
        }

        private func publishFocus(_ focused: Bool, from view: UITextView) {
            let bindingAtEvent = parent.isFocused
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, self.isActive, let view,
                      view.isFirstResponder == focused,
                      self.parent.isFocused == bindingAtEvent else { return }
                // 点击输入框/收起键盘也回写绑定；若外层已经发出新焦点请求，丢弃过时事件。
                if self.parent.isFocused != focused { self.parent.isFocused = focused }
            }
        }
    }

    /// 注入剪贴板便于用独立 UIPasteboard 测试图片；线上默认使用系统通用剪贴板。
    /// UIKit 的 super.paste 自行读取通用剪贴板，普通文字测试因此应使用并恢复 .general。
    final class ComposerTextView: UITextView {
        private let pasteboard: UIPasteboard
        var onPasteImages: (([UIImage]) -> Void)?
        var onMoveToWindow: (() -> Void)?

        init(pasteboard: UIPasteboard = .general) {
            self.pasteboard = pasteboard
            super.init(frame: .zero, textContainer: nil)
            backgroundColor = .clear
            textContainerInset = .zero
            textContainer.lineFragmentPadding = 0
            isScrollEnabled = false
            // 禁止富文本编辑，文字粘贴仍由系统负责选区替换、撤销和输入法行为。
            allowsEditingTextAttributes = false
            font = .systemFont(ofSize: Tokens.Typography.bodyTextLarge.size)
            textColor = UIColor(Tokens.Colors.textPrimary)
            tintColor = UIColor(Tokens.Colors.primary)
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            accessibilityIdentifier = "chat.input"
            accessibilityLabel = "消息"
            accessibilityHint = "输入英文消息"
        }

        // 此控件只由 SwiftUI 创建，不从 storyboard 反序列化。
        required init?(coder: NSCoder) { return nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onMoveToWindow?() }
        }

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)) {
                guard isEditable else { return false }
                // 菜单可能被系统反复查询；hasImages 只检查类型，不提前读取图片内容。
                if pasteboard.hasImages { return true }
            }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            guard isEditable else { return }
            // 只有用户真正执行粘贴时才取图片。图片优先，即便同一剪贴板还带有文字，
            // 也不将图片转换成字符串或 NSTextAttachment 插入消息正文。
            if pasteboard.hasImages {
                let images = pasteboard.images ?? []
                // 全量交给现有图片模型决定数量上限，输入控件不再维护另一套限制。
                if !images.isEmpty { onPasteImages?(images) }
                // 解码失败也不退回富文本粘贴，避免损坏的图片变成正文中的附件。
                return
            }
            super.paste(sender)
        }

        func composerSize(for width: CGFloat) -> CGSize {
            let lineHeight = font?.lineHeight ?? UIFont.preferredFont(forTextStyle: .body).lineHeight
            let minimumHeight = ceil(lineHeight)
            let maximumHeight = ceil(lineHeight * 5)
            let naturalHeight = ceil(super.sizeThatFits(
                CGSize(width: width, height: .greatestFiniteMagnitude)
            ).height)
            let shouldScroll = naturalHeight > maximumHeight
            // 不截断文本，也不限制 textContainer 的行数；超过五行后仍能滚动编辑全部消息。
            if isScrollEnabled != shouldScroll { isScrollEnabled = shouldScroll }
            return CGSize(width: width, height: min(max(naturalHeight, minimumHeight), maximumHeight))
        }
    }
}

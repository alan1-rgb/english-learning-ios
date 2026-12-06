import SwiftUI
import UIKit

/// SwiftUI 负责显示状态，UIKit 保留最初按下的那根手指，滑出按钮后仍能收到松手事件。
@MainActor
struct ChatHoldToTalkButton: UIViewRepresentable {
    @ObservedObject var model: ChatVoiceInputModel

    func makeUIView(context: Context) -> HoldControl {
        let control = HoldControl()
        control.model = model
        return control
    }

    func updateUIView(_ uiView: HoldControl, context: Context) {
        // 若父页面替换模型，先结束旧模型的手势，不能把旧触摸交给新会话。
        if uiView.model !== model {
            uiView.cancelTouch()
            uiView.model = model
        }
        // 开始录音后 canRecord 会变为 false；holding 时必须保持可用，否则 UIKit 会取消原触摸。
        uiView.isEnabled = model.isHolding || model.canRecord
        uiView.alpha = uiView.isEnabled ? 1 : 0.55
        let title: String
        switch model.phase {
        case .permission: title = "等待麦克风权限…"
        case .processing: title = "正在上传 / 转写…"
        default:
            switch model.gesture.state {
            case .cancelZone: title = "松开取消"
            case .transcribeZone: title = "松开转文字"
            default: title = model.isHolding ? "松开发送，上滑选择" : "按住说话"
            }
        }
        uiView.titleLabel.text = title
        uiView.accessibilityLabel = title
        uiView.accessibilityTraits = uiView.isEnabled ? [.button] : [.button, .notEnabled]
        let color = model.gesture.state == .cancelZone ? Color.red : Tokens.Colors.primary
        uiView.titleLabel.textColor = UIColor(color)
        uiView.backgroundColor = UIColor(color.opacity(model.isHolding ? 0.18 : 0.10))
    }

    static func dismantleUIView(_ uiView: HoldControl, coordinator: ()) {
        // 页面消失也属于取消，绝不能把清理工作当成“用户松开发送”。
        uiView.cancelTouch()
        uiView.model = nil
    }

    final class HoldControl: UIControl {
        weak var model: ChatVoiceInputModel?
        let titleLabel = UILabel()
        private var holdTimer: Timer?
        private var activeTouch: UITouch?
        private var beganHold = false
        private weak var touchWindow: UIWindow?
        private var initialOrigin = CGPoint.zero
        private var initialWidth: CGFloat = 0
        private var latestPoint = CGPoint.zero

        // 弱引用不延长父滚动视图的寿命；只记住由本按钮暂停的手势，结束后恢复它们。
        private struct PausedPan {
            weak var recognizer: UIPanGestureRecognizer?
        }
        private var pausedPans: [PausedPan] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            isMultipleTouchEnabled = false
            isExclusiveTouch = true
            layer.cornerRadius = Tokens.Radius.button
            titleLabel.font = .preferredFont(forTextStyle: .headline)
            titleLabel.adjustsFontForContentSizeCategory = true
            titleLabel.textAlignment = .center
            titleLabel.numberOfLines = 1
            titleLabel.adjustsFontSizeToFitWidth = true
            titleLabel.minimumScaleFactor = 0.65
            titleLabel.isUserInteractionEnabled = false
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(titleLabel)
            NSLayoutConstraint.activate([
                titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Tokens.Spacing.sm),
                titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Tokens.Spacing.sm),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            isAccessibilityElement = true
            accessibilityIdentifier = "chat.voice.hold"
            accessibilityHint = "按住约零点二秒开始录音；上滑到左侧取消，右侧转文字，直接松开发送。"
        }

        // 此控件由 SwiftUI 代码创建，不支持从 storyboard 解码。
        required init?(coder: NSCoder) { return nil }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: 52)
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard isEnabled, activeTouch == nil, model?.canRecord == true,
                  let touch = touches.first, let window = window else { return }
            activeTouch = touch
            touchWindow = window
            // 保存按下瞬间的位置。浮层、提示文字或父容器刷新都不能改变本轮滑动的坐标原点。
            initialOrigin = convert(bounds.origin, to: window)
            initialWidth = bounds.width
            updatePoint(touch)
            pauseScrolling()
            holdTimer?.invalidate()
            let timer = Timer(timeInterval: 0.2, target: self, selector: #selector(recognizeHold),
                              userInfo: nil, repeats: false)
            holdTimer = timer
            // common 模式在手指跟踪期间也会触发，避免长按定时器被滚动运行循环推迟。
            RunLoop.main.add(timer, forMode: .common)
        }

        @objc private func recognizeHold() {
            holdTimer?.invalidate()
            holdTimer = nil
            guard activeTouch != nil, window != nil, let model = model, model.canRecord else { return }
            model.beginPress()
            beganHold = model.isHolding
            // 用户可能在等待这 0.2 秒时已向上移动，开始后立即应用最新位置。
            if beganHold { moveModel() }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = activeTouch, touches.contains(touch) else { return }
            updatePoint(touch)
            if beganHold { moveModel() }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = activeTouch, touches.contains(touch) else { return }
            updatePoint(touch)
            let shouldEnd = beganHold
            if shouldEnd { moveModel() }
            // 先释放计时器和滚动锁，再触发业务回调；回调可能立刻让 SwiftUI 移除此视图。
            clearTouch()
            if shouldEnd { model?.endPress() }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let touch = activeTouch, touches.contains(touch) else { return }
            cancelTouch()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { cancelTouch() }
        }

        func cancelTouch() {
            let shouldCancel = beganHold
            clearTouch()
            if shouldCancel { model?.cancelHold() }
        }

        private func updatePoint(_ touch: UITouch) {
            guard let window = touchWindow else { return }
            let point = touch.location(in: window)
            latestPoint = CGPoint(x: point.x - initialOrigin.x, y: point.y - initialOrigin.y)
        }

        private func moveModel() {
            model?.move(x: Double(latestPoint.x), y: Double(latestPoint.y), width: Double(initialWidth))
        }

        private func pauseScrolling() {
            // 仅在本次触摸期间暂停祖先 ScrollView 的拖动，不修改内容偏移或布局。
            // 从按下就暂停，避免长按尚未识别时父容器先抢走触摸；系统取消仍走取消路径。
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView, scroll.panGestureRecognizer.isEnabled {
                    pausedPans.append(PausedPan(recognizer: scroll.panGestureRecognizer))
                    scroll.panGestureRecognizer.isEnabled = false
                }
                ancestor = view.superview
            }
        }

        private func clearTouch() {
            holdTimer?.invalidate()
            holdTimer = nil
            activeTouch = nil
            beganHold = false
            touchWindow = nil
            let pans = pausedPans
            pausedPans.removeAll()
            for pan in pans { pan.recognizer?.isEnabled = true }
        }
    }
}

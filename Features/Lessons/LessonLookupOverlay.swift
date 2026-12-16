import SwiftUI
import UIKit

/// 把当前句文字的边界传到页面覆盖层；透明关闭区域给手柄留孔，拖选不会被误判成关闭。
struct LessonLookupAnchorKey: PreferenceKey {
    static var defaultValue: [Int: Anchor<CGRect>] = [:]
    static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct LessonLookupDismissShape: Shape {
    let selectionRect: CGRect
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        // 只有实际选区需要给手柄留孔。其他面板必须拦截整个页面，包括左上角返回按钮。
        if !selectionRect.isEmpty { path.addRect(selectionRect.insetBy(dx: -22, dy: -22)) }
        return path
    }
}

/// 记录的是 UIScrollView 像素偏移，不是句子编号；这样关闭时能恢复到同一行的同一位置。
/// 仅选区被卡片覆盖才暂时滚动，且不写课文进度、不调用播放或暂停方法。
@MainActor
final class LessonLookupViewport: ObservableObject {
    weak var scrollView: UIScrollView?
    private var savedOffset: CGPoint?
    private var savedInsets: UIEdgeInsets?

    func reveal(selection: CGRect, above card: CGRect) {
        guard let scrollView = scrollView else { return }
        if savedOffset == nil {
            savedOffset = scrollView.contentOffset
            savedInsets = scrollView.contentInset
        }
        let overlap = selection.maxY + 22 - card.minY
        guard overlap > 0, let original = savedInsets else { return }
        // 为最后一句提供临时滚动余量，避免 UIKit 把它夹回最底部；关闭后原样还原。
        var inset = original
        inset.bottom += card.height + 44
        scrollView.contentInset = inset
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x,
                                           y: scrollView.contentOffset.y + overlap), animated: false)
    }

    func restore() {
        guard let offset = savedOffset else { return }
        if let insets = savedInsets { scrollView?.contentInset = insets }
        scrollView?.setContentOffset(offset, animated: false)
        savedOffset = nil
        savedInsets = nil
    }
}

/// 探针放在 ScrollView 的正文背景中，只寻找自己的祖先，不扫描其他页面或使用私有 API。
struct LessonLookupScrollProbe: UIViewRepresentable {
    let viewport: LessonLookupViewport
    func makeUIView(context: Context) -> Probe { Probe(viewport: viewport) }
    func updateUIView(_ uiView: Probe, context: Context) { uiView.connect() }

    final class Probe: UIView {
        let viewport: LessonLookupViewport
        init(viewport: LessonLookupViewport) {
            self.viewport = viewport
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() { super.didMoveToWindow(); connect() }
        func connect() {
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { viewport.scrollView = scroll; return }
                ancestor = view.superview
            }
        }
    }
}

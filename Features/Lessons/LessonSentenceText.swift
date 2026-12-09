import SwiftUI
import UIKit

/// 点词和点句使用同一播放入口；只有按住 200ms 才选择英文并显示释义卡。
struct LessonSentenceText: View {
    let presentation: LessonSentencePresentation
    let index: Int
    var selectedWord: LessonLookupWord? = nil
    let selectSentence: () -> Void
    let lookup: (LessonLookupWord) -> Void
    @ScaledMetric(relativeTo: .body) private var englishSize = Tokens.Typography.bodyTextMedium.size
    @ScaledMetric(relativeTo: .footnote) private var translationSize = Tokens.Typography.bodyTextSmall.size
    // 目标行高取正文字号的 1.35 倍（默认 21.6pt），表示整行高度而非额外插入的空白。
    // 与字号一起随 Dynamic Type 缩放，长英文、译文自然换行时仍保持紧凑且不会裁字。
    @ScaledMetric(relativeTo: .body) private var lineHeight = Tokens.Typography.bodyTextMedium.size * 1.35

    var body: some View {
        LessonInteractiveText(presentation: presentation, index: index, englishSize: englishSize,
                              translationSize: translationSize, lineHeight: lineHeight, selectedWord: selectedWord,
                              selectSentence: selectSentence, lookup: lookup)
            .frame(minHeight: lineHeight, alignment: .leading)
    }
}

/// 沿用 UITextView 的自然换行与高度测量，关闭系统选词菜单，避免系统长按与 200ms 手势争抢。
struct LessonInteractiveText: UIViewRepresentable {
    let presentation: LessonSentencePresentation
    let index: Int
    let englishSize: CGFloat
    let translationSize: CGFloat
    // 将外层缩放后的目标行高交给 TextKit，才能同时影响自然换行、测高和选区几何位置。
    var lineHeight: CGFloat = Tokens.Typography.bodyTextMedium.size * 1.35
    var selectedWord: LessonLookupWord? = nil
    let selectSentence: () -> Void
    let lookup: (LessonLookupWord) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> LessonSelectionTextView {
        let view = LessonSelectionTextView()
        context.coordinator.install(on: view)
        return view
    }

    func updateUIView(_ view: LessonSelectionTextView, context: Context) {
        context.coordinator.parent = self
        let content = attributedText
        // 播放刷新不能重装相同文本，否则会抹掉正在拖动的选区和文字排版。
        // UIKit 会为中文补上字体回退属性，因此要比较上次输入，不能比较排版后的 attributedText。
        if context.coordinator.lastContent != content {
            context.coordinator.lastContent = content
            view.attributedText = content
        }
        if selectedWord == nil { view.selection = nil }
        else if let word = selectedWord, !view.isDraggingSelection, view.selection?.word != word {
            // LazyVStack 可能重建刚滚入屏幕的 UITextView；从页面选区恢复高亮，不重新查词。
            view.selection = LessonTextSelection(english: presentation.english ?? "", word: word)
        }
        view.setNeedsLayout()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: LessonSelectionTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    var attributedText: NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        let english = presentation.english ?? ""
        if !english.isEmpty {
            result.append(NSAttributedString(string: english, attributes: [
                .font: UIFont.systemFont(ofSize: englishSize),
                .foregroundColor: UIColor(Tokens.Colors.textPrimary),
                .kern: Tokens.Typography.bodyTextMedium.letterSpacing
            ]))
        }
        if let translation = presentation.translation ?? presentation.placeholder {
            // 换行只追加在完整英文之后，英文起点与 UTF-16 下标不变，长按查词仍命中原词。
            let separator = english.isEmpty ? "" : "\n"
            let text = presentation.placeholder == nil ? translation : "\(index + 1). \(translation)"
            result.append(NSAttributedString(string: separator + text, attributes: [
                .font: UIFont.systemFont(ofSize: translationSize),
                .foregroundColor: UIColor(Tokens.Colors.textTertiary),
                .kern: Tokens.Typography.bodyTextSmall.letterSpacing
            ]))
        }
        // 英文和译文各起一行，共用紧凑的最小行高，不额外叠加段前或段后间距。
        // 只设最小值、不设最大值：中文回退字体、重音符号及辅助大字号可按实际需要撑高。
        // 首句也走同一逻辑，不把 Lesson 2 / 第2课之类的内容另行放大成标题。
        if result.length > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = lineHeight
            result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: LessonInteractiveText
        weak var textView: LessonSelectionTextView?
        var lastContent: NSAttributedString?
        init(parent: LessonInteractiveText) { self.parent = parent }

        func install(on view: LessonSelectionTextView) {
            textView = view
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(longPress(_:)))
            // 标识本功能的手势，避免测试或调试把 UITextView 自带的内部长按识别器当作查词。
            hold.name = "lesson.lookup.longPress"
            hold.minimumPressDuration = 0.2
            // 按下后移动超过容差会失败，因此滚动课文不会打开查词卡。
            hold.allowableMovement = 10
            hold.delegate = self
            view.addGestureRecognizer(hold)
            let tap = UITapGestureRecognizer(target: self, action: #selector(selectSentence))
            tap.delegate = self
            tap.require(toFail: hold)
            view.addGestureRecognizer(tap)
            view.didFinishSelection = { [weak self] word in self?.parent.lookup(word) }
            // VoiceOver 无需精确长按：自定义操作可先选中首词，再用两端的可调节手柄扩选。
            view.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "选择英文查词", target: self,
                                                                           selector: #selector(accessibleLookup))]
        }

        @objc func selectSentence() { parent.selectSentence() }

        @objc func accessibleLookup() -> Bool {
            guard let view = textView, let word = LessonLookupWord.words(in: parent.presentation.english ?? "").first else { return false }
            return beginSelection(at: word.range.location, in: view)
        }

        @objc func longPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let view = textView,
                  let character = view.character(at: gesture.location(in: view), exact: true) else { return }
            _ = beginSelection(at: character, in: view)
        }

        @discardableResult
        func beginSelection(at character: Int, in view: LessonSelectionTextView) -> Bool {
            guard let selection = LessonTextSelection(english: parent.presentation.english ?? "", character: character) else { return false }
            view.selection = selection
            parent.lookup(selection.word)
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            // 手柄拥有自己的拖动动作，不得同时触发点句或再开始一次长按。
            !(touch.view is LessonSelectionHandle)
        }
    }
}

/// 高亮层与两端手柄只画在正文上，不改变字符串、行高或 ScrollView 的内容高度。
final class LessonSelectionTextView: UITextView {
    var selection: LessonTextSelection? { didSet { setNeedsLayout() } }
    var didFinishSelection: ((LessonLookupWord) -> Void)?
    private var highlights: [CALayer] = []
    private var selectionBeforeDrag: LessonTextSelection?
    private(set) var isDraggingSelection = false
    let startHandle = LessonSelectionHandle(edge: .start)
    let endHandle = LessonSelectionHandle(edge: .end)

    init() {
        // TextKit 1 需要完整的「文字存储 → 排版管理器 → 容器」关系。
        // 不能把孤立的 NSTextContainer 传给 UITextView，否则系统会在初始化时抛出异常。
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: .zero)
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = false
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        clipsToBounds = false
        for handle in [startHandle, endHandle] {
            addSubview(handle)
            handle.isHidden = true
            let pan = UIPanGestureRecognizer(target: self, action: #selector(dragHandle(_:)))
            handle.addGestureRecognizer(pan)
            handle.adjust = { [weak self, weak handle] forward in
                guard let self = self, let handle = handle, var selection = self.selection else { return }
                let words = LessonLookupWord.words(in: selection.english)
                let current = handle.edge == .start ? selection.first : selection.last
                let next = min(max(current + (forward ? 1 : -1), 0), words.count - 1)
                selection.move(handle.edge, to: words[next].range.location)
                self.selection = selection
                self.didFinishSelection?(selection.word)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView {
                // 抓住手柄时先判断手柄拖动，避免父 ScrollView 把扩选当成整页滚动。
                for handle in [startHandle, endHandle] {
                    for gesture in handle.gestureRecognizers ?? [] { scroll.panGestureRecognizer.require(toFail: gesture) }
                }
                break
            }
            ancestor = view.superview
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        highlights.forEach { $0.removeFromSuperlayer() }
        highlights = []
        startHandle.isHidden = selection == nil
        endHandle.isHidden = selection == nil
        guard let selection = selection else { return }
        let range = selection.word.range
        guard NSMaxRange(range) <= (text as NSString).length else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs,
                                             in: textContainer) { [self] rect, _ in
            let highlight = CALayer()
            highlight.frame = rect
            highlight.backgroundColor = UIColor(Tokens.Colors.primary).withAlphaComponent(0.2).cgColor
            // 半透明层不会遮住字形，也不依赖修改 attributedText 来显示选择。
            layer.addSublayer(highlight)
            highlights.append(highlight)
        }
        guard glyphs.length > 0 else { return }
        let first = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 1), in: textContainer)
        let last = layoutManager.boundingRect(forGlyphRange: NSRange(location: NSMaxRange(glyphs) - 1, length: 1), in: textContainer)
        startHandle.frame = CGRect(x: first.minX - 22, y: first.minY - 12, width: 44, height: max(44, first.height + 12))
        endHandle.frame = CGRect(x: last.maxX - 22, y: last.minY, width: 44, height: max(44, last.height + 12))
        bringSubviewToFront(startHandle)
        bringSubviewToFront(endHandle)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // 扩大到 44pt 的透明触摸区让新手也能抓住小手柄；交叠时取距离较近的一端。
        let handles = [startHandle, endHandle].filter { !$0.isHidden && $0.frame.contains(point) }
        if let handle = handles.min(by: { abs($0.center.x - point.x) < abs($1.center.x - point.x) }) { return handle }
        return super.hitTest(point, with: event)
    }

    func character(at point: CGPoint, exact: Bool) -> Int? {
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        // 长按只接受真实字形，行尾空白不能被误认成最后一个单词；拖手柄则允许空白吸附。
        if exact && !layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(point) { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    @objc private func dragHandle(_ gesture: UIPanGestureRecognizer) {
        guard let handle = gesture.view as? LessonSelectionHandle, var selection = selection else { return }
        if gesture.state == .began {
            selectionBeforeDrag = selection
            isDraggingSelection = true
        }
        if gesture.state == .began || gesture.state == .changed || gesture.state == .ended {
            // 用手指的平移量移动端点，避免抓住 44pt 触摸区边缘时选区突然跳到相邻行。
            let range = selection.word.range
            let offset = handle.edge == .start ? range.location : max(range.location, NSMaxRange(range) - 1)
            let glyph = layoutManager.glyphIndexForCharacter(at: offset)
            let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
            let delta = gesture.translation(in: self)
            if let character = character(at: CGPoint(x: rect.midX + delta.x, y: rect.midY + delta.y), exact: false) {
                selection.move(handle.edge, to: character)
                self.selection = selection
                // 只在实际吸附到新词时消耗位移，小幅移动可以积累到跨过一个词。
                if selection.word.range != range { gesture.setTranslation(.zero, in: self) }
            }
        }
        if gesture.state == .ended {
            isDraggingSelection = false
            selectionBeforeDrag = nil
            didFinishSelection?(selection.word)
        } else if gesture.state == .cancelled || gesture.state == .failed {
            // 系统中断拖动时回到松手前的查询范围，不能让显示的词组和卡片内容不一致。
            self.selection = selectionBeforeDrag
            selectionBeforeDrag = nil
            isDraggingSelection = false
        }
    }
}

/// 细线指出文字边界，圆点提示拖动方向；可访问性用户通过上/下轻扫逐词调整。
final class LessonSelectionHandle: UIView {
    let edge: LessonTextSelection.Handle
    var adjust: ((Bool) -> Void)?

    init(edge: LessonTextSelection.Handle) {
        self.edge = edge
        super.init(frame: .zero)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityLabel = edge == .start ? "选区起点" : "选区终点"
        accessibilityTraits = .adjustable
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func accessibilityIncrement() { adjust?(true) }
    override func accessibilityDecrement() { adjust?(false) }

    override func draw(_ rect: CGRect) {
        UIColor(Tokens.Colors.primary).setFill()
        UIBezierPath(rect: CGRect(x: rect.midX - 1, y: 6, width: 2, height: rect.height - 12)).fill()
        let y: CGFloat = edge == .start ? 0 : rect.height - 12
        UIBezierPath(ovalIn: CGRect(x: rect.midX - 6, y: y, width: 12, height: 12)).fill()
    }
}

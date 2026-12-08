import SwiftUI
import UIKit

/// 使用系统文字排版保留英文、小字译文和自然换行；每个英文单词是独立的可交互链接。
/// 链接只在当前视图内查词，不打开浏览器；其余文字和行内空白仍调用原来的点句播放。
struct LessonSentenceText: View {
    let presentation: LessonSentencePresentation
    let index: Int
    let selectSentence: () -> Void
    let lookup: (LessonLookupWord) -> Void
    @ScaledMetric(relativeTo: .body) private var englishSize = Tokens.Typography.bodyTextMedium.size
    @ScaledMetric(relativeTo: .footnote) private var translationSize = Tokens.Typography.bodyTextSmall.size
    @ScaledMetric(relativeTo: .body) private var lineHeight = Tokens.Typography.bodyTextMedium.lineHeight

    var body: some View {
        LessonInteractiveText(presentation: presentation, index: index, englishSize: englishSize,
                              translationSize: translationSize, selectSentence: selectSentence, lookup: lookup)
            .frame(minHeight: lineHeight, alignment: .leading)
    }
}

/// UITextView 在 iOS 16 上支持按给定宽度测量高度，长句及辅助大字号不需要截断或固定行数。
/// 样式只取现有 Speaker 令牌；这里只借用 UIKit 的文字与链接行为，没有新的设计常量。
struct LessonInteractiveText: UIViewRepresentable {
    let presentation: LessonSentencePresentation
    let index: Int
    let englishSize: CGFloat
    let translationSize: CGFloat
    let selectSentence: () -> Void
    let lookup: (LessonLookupWord) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.delegate = context.coordinator
        // 不使用系统蓝色/下划线覆盖原来的正文令牌；VoiceOver 仍能识别各个单词链接。
        view.linkTextAttributes = [.foregroundColor: UIColor(Tokens.Colors.textPrimary)]
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.selectSentence))
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let content = attributedText
        // 播放进度会频繁刷新父视图；正文未变化时不重装文本，避免清除选择或打断长按。
        if view.attributedText != content { view.attributedText = content }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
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
            for word in LessonLookupWord.words(in: english) {
                result.addAttribute(.link, value: word.url, range: word.range)
            }
        }
        if let translation = presentation.translation ?? presentation.placeholder {
            let separator = english.isEmpty ? "" : " "
            let text = presentation.placeholder == nil ? translation : "\(index + 1). \(translation)"
            result.append(NSAttributedString(string: separator + text, attributes: [
                .font: UIFont.systemFont(ofSize: translationSize),
                .foregroundColor: UIColor(Tokens.Colors.textTertiary),
                .kern: Tokens.Typography.bodyTextSmall.letterSpacing
            ]))
        }
        return result
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: LessonInteractiveText
        init(parent: LessonInteractiveText) { self.parent = parent }

        @objc func selectSentence() { parent.selectSentence() }

        func textView(_ textView: UITextView, shouldInteractWith URL: URL, in characterRange: NSRange,
                      interaction: UITextItemInteraction) -> Bool {
            // 系统分别用 invokeDefaultAction / presentActions 表示点按与长按链接。
            // 两者走同一个 sheet 入口，并返回 false 阻止浏览器、链接预览和系统操作菜单。
            if let word = LessonLookupWord.words(in: parent.presentation.english ?? "").first(where: { $0.url == URL }) {
                parent.lookup(word)
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = gestureRecognizer.view as? UITextView else { return false }
            return !isWord(at: touch.location(in: view), in: view)
        }

        private func isWord(at point: CGPoint, in view: UITextView) -> Bool {
            // 先检查真实字形边界，避免点到一行尾部的空白却被 closestPosition 误判成最后一个词。
            let manager = view.layoutManager
            let glyph = manager.glyphIndex(for: point, in: view.textContainer)
            guard glyph < manager.numberOfGlyphs,
                  manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textContainer).contains(point)
            else { return false }
            let character = manager.characterIndexForGlyph(at: glyph)
            return view.attributedText.attribute(.link, at: character, effectiveRange: nil) != nil
        }
    }
}

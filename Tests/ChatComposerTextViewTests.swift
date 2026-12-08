import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import EnglishLearning

/// 测试实际调用 UITextView.paste，而不是直接调用图片回调，确保覆盖系统粘贴入口。
@MainActor
final class ChatComposerTextViewTests: XCTestCase {
    func testImagePasteDeliversEveryImageWithoutChangingTextOrSelection() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        // 故意放入多张图片，输入控件不得提前按业务层的数量上限截断。
        let images = (1...8).map { makeImage(width: $0) }
        board.images = images
        let view = ChatComposerTextView.ComposerTextView(pasteboard: board)
        view.text = "保留原来的正文"
        view.selectedRange = NSRange(location: 2, length: 2)
        var received: [[UIImage]] = []
        view.onPasteImages = { received.append($0) }

        XCTAssertTrue(view.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        XCTAssertTrue(received.isEmpty, "检查菜单不能执行粘贴回调")
        view.paste(nil)

        let pasted = try XCTUnwrap(received.first)
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(pasted.count, images.count)
        XCTAssertEqual(pasted.map(\.size), images.map(\.size), "保持多张图片的顺序")
        XCTAssertEqual(view.text, "保留原来的正文")
        XCTAssertEqual(view.selectedRange, NSRange(location: 2, length: 2))
        assertNoAttachments(in: view)
    }

    func testImageTakesPrecedenceOverTextInSameClipboardItem() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.items = [[
            UTType.png.identifier: try XCTUnwrap(makeImage(width: 2).pngData()),
            UTType.utf8PlainText.identifier: Data("不应进入正文".utf8)
        ]]
        let view = ChatComposerTextView.ComposerTextView(pasteboard: board)
        view.text = "草稿"
        var count = 0
        view.onPasteImages = { count += $0.count }

        view.paste(nil)

        XCTAssertEqual(count, 1)
        XCTAssertEqual(view.text, "草稿")
        assertNoAttachments(in: view)
    }

    func testPlainTextUsesSystemPasteAndUpdatesBinding() async {
        // super.paste 的剪贴板由 UIKit 固定为 .general，不能注入替代品。
        // 仅此类原生文字测试暂存并恢复通用剪贴板，图片测试全部使用独立剪贴板。
        let board = UIPasteboard.general
        let savedItems = board.items
        defer { board.items = savedItems }
        board.string = "你好\nworld"
        let pasted = expectation(description: "系统粘贴后 delegate 回写正文")
        var draft = "hello old!"
        let component = ChatComposerTextView(
            text: Binding(get: { draft }, set: {
                draft = $0
                if $0 == "hello 你好\nworld!" { pasted.fulfill() }
            }),
            isFocused: .constant(true),
            onPasteImages: { _ in XCTFail("普通文字不应触发图片回调") }
        )
        let coordinator = component.makeCoordinator()
        let view = ChatComposerTextView.ComposerTextView(pasteboard: board)
        view.delegate = coordinator
        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))
        let window = host(view)
        defer { window.isHidden = true }
        XCTAssertTrue(view.becomeFirstResponder())
        view.selectedRange = NSRange(location: 6, length: 3)

        view.paste(nil)
        // UIKit 可能通过 item provider 异步载入文字；等待真正的编辑回调，而非固定延时。
        await fulfillment(of: [pasted], timeout: 3)

        XCTAssertEqual(view.text, "hello 你好\nworld!")
        XCTAssertEqual(draft, view.text)
        assertNoAttachments(in: view)
    }

    func testEmptyClipboardDoesNotModifyTextOrCallImageCallback() async {
        let board = UIPasteboard.general
        let savedItems = board.items
        defer { board.items = savedItems }
        board.items = []
        let view = ChatComposerTextView.ComposerTextView(pasteboard: board)
        view.text = "保留草稿"
        view.selectedRange = NSRange(location: 1, length: 2)
        view.onPasteImages = { _ in XCTFail("空剪贴板不能产生图片") }
        let window = host(view)
        defer { window.isHidden = true }
        XCTAssertTrue(view.becomeFirstResponder())

        XCTAssertFalse(view.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        view.paste(nil)
        await drainMainQueue()

        XCTAssertEqual(view.text, "保留草稿")
        XCTAssertEqual(view.selectedRange, NSRange(location: 1, length: 2))
        assertNoAttachments(in: view)
    }

    func testDisabledInputRejectsImagePaste() {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.image = makeImage(width: 1)
        let view = ChatComposerTextView.ComposerTextView(pasteboard: board)
        view.isEditable = false
        view.onPasteImages = { _ in XCTFail("禁用输入框不能粘贴图片") }
        XCTAssertFalse(view.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil))
        view.paste(nil)
        XCTAssertEqual(view.text, "")
    }

    func testHeightGrowsToFiveLinesThenScrollsAndShrinksAgain() {
        let view = ChatComposerTextView.ComposerTextView()
        view.font = .systemFont(ofSize: Tokens.Typography.bodyTextLarge.size)
        let lineHeight = view.font!.lineHeight
        let emptySize = view.composerSize(for: 320)
        XCTAssertGreaterThanOrEqual(emptySize.height, ceil(lineHeight))
        XCTAssertFalse(view.isScrollEnabled)

        view.text = "第一行\n第二行\n第三行"
        let threeLines = view.composerSize(for: 320)
        XCTAssertGreaterThan(threeLines.height, emptySize.height)
        XCTAssertFalse(view.isScrollEnabled)

        view.text = Array(repeating: "消息", count: 12).joined(separator: "\n")
        XCTAssertEqual(view.composerSize(for: 320).height, ceil(lineHeight * 5))
        XCTAssertTrue(view.isScrollEnabled)
        XCTAssertEqual(view.text.components(separatedBy: "\n").count, 12, "超出行数仍保留全部正文")

        view.text = "短消息"
        XCTAssertEqual(view.composerSize(for: 320).height, emptySize.height)
        XCTAssertFalse(view.isScrollEnabled, "删回短消息后恢复自动增长")
    }

    func testWrappingAndLargerFontRecomputeHeight() {
        let view = ChatComposerTextView.ComposerTextView()
        view.text = String(repeating: "中文消息", count: 10)
        let wide = view.composerSize(for: 600)
        let narrow = view.composerSize(for: 120)
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertTrue(view.isScrollEnabled)

        // UIKit 接收的是 ScaledMetric 计算后的字体；这里模拟辅助大字号，验证五行上限随之增长。
        view.font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: Tokens.Typography.bodyTextLarge.size),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        )
        XCTAssertGreaterThan(view.composerSize(for: 120).height, narrow.height)
        XCTAssertEqual(view.composerSize(for: 120).height, ceil(view.font!.lineHeight * 5))
    }

    func testMarkedTextSurvivesSwiftUIUpdateUntilChineseCompositionCommits() {
        var draft = ""
        let component = ChatComposerTextView(
            text: Binding(get: { draft }, set: { draft = $0 }),
            isFocused: .constant(true), onPasteImages: { _ in }
        )
        let coordinator = component.makeCoordinator()
        let view = ChatComposerTextView.ComposerTextView()
        view.delegate = coordinator
        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))
        let window = host(view)
        defer { window.isHidden = true }
        XCTAssertTrue(view.becomeFirstResponder())
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0))
        XCTAssertNotNil(view.markedTextRange)
        coordinator.textViewDidChange(view)
        XCTAssertEqual(draft, "", "未确认的拼音不应覆盖已提交正文")

        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))
        XCTAssertEqual(view.text, "ni")
        XCTAssertNotNil(view.markedTextRange, "父视图重绘不能清除输入法候选状态")

        view.setMarkedText("你", selectedRange: NSRange(location: 1, length: 0))
        view.unmarkText()
        coordinator.textViewDidChange(view)
        XCTAssertEqual(draft, "你")
    }

    func testFocusBindingSupportsExternalRefocusAndUserDismissal() async {
        var focused = false
        var focusWrites = 0
        let component = ChatComposerTextView(
            text: .constant("编辑重发的草稿"),
            isFocused: Binding(get: { focused }, set: { focused = $0; focusWrites += 1 }),
            onPasteImages: { _ in }
        )
        let coordinator = component.makeCoordinator()
        let view = ChatComposerTextView.ComposerTextView()
        view.delegate = coordinator
        let window = host(view)
        defer { window.isHidden = true }
        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))
        await drainMainQueue()
        XCTAssertFalse(view.isFirstResponder)

        focused = true
        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))
        XCTAssertEqual(focusWrites, 0, "updateUIView 期间不能同步回写 Binding")
        await drainMainQueue()
        XCTAssertTrue(view.isFirstResponder, "编辑重发将绑定设为 true 后必须重新获得焦点")

        view.resignFirstResponder()
        await drainMainQueue()
        XCTAssertFalse(focused, "用户收起键盘也要更新 SwiftUI 焦点")

        view.becomeFirstResponder()
        await drainMainQueue()
        XCTAssertTrue(focused, "用户点击输入框也要回写焦点")

        focused = false
        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))
        await drainMainQueue()
        XCTAssertFalse(view.isFirstResponder)
    }

    func testUnchangedTextPreservesSelectionAndViewUsesExternalDecoration() {
        let component = ChatComposerTextView(
            text: .constant("保留选区"), isFocused: .constant(false), onPasteImages: { _ in }
        )
        let coordinator = component.makeCoordinator()
        let view = ChatComposerTextView.ComposerTextView()
        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))
        view.selectedRange = NSRange(location: 1, length: 2)
        coordinator.apply(component, to: view, font: .systemFont(ofSize: 20))

        XCTAssertEqual(view.selectedRange, NSRange(location: 1, length: 2))
        XCTAssertEqual(view.accessibilityIdentifier, "chat.input")
        XCTAssertEqual(view.accessibilityLabel, "消息")
        XCTAssertEqual(view.textContainerInset, .zero)
        XCTAssertEqual(view.textContainer.lineFragmentPadding, 0)
        XCTAssertEqual(view.backgroundColor, UIColor.clear)
    }

    /// 用极小图片减少测试内存；颜色沿用设计令牌，尺寸用于检查多图顺序。
    private func makeImage(width: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: CGFloat(width), height: 1), format: format).image { context in
            UIColor(Tokens.Colors.primary).setFill()
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: 1))
        }
    }

    private func assertNoAttachments(in view: UITextView, file: StaticString = #filePath, line: UInt = #line) {
        let content = view.attributedText ?? NSAttributedString(string: "")
        content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: content.length)) { value, _, _ in
            XCTAssertNil(value, "图片不应嵌入正文", file: file, line: line)
        }
    }

    /// 真正加入窗口才能测试第一响应者以及 UIKit 的原生文字粘贴。
    private func host(_ view: UIView) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.addSubview(view)
        view.frame = CGRect(x: 20, y: 100, width: 320, height: 120)
        window.makeKeyAndVisible()
        return window
    }

    private func drainMainQueue() async {
        // 焦点同步和 delegate 回写各排队一次；通过队列屏障等待两轮，不依赖任意睡眠时间。
        for _ in 0..<2 {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }
}

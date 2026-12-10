import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 真正挂载 Layout 测量短句与长句，避免仅断言常量却漏掉 SwiftUI 把短气泡撑满的问题。
@MainActor
final class ChatCompactLayoutTests: XCTestCase {
    func testShortBubbleFitsContentAndAlignsTrailing() async throws {
        let frame = try await measureBubble(text: "Hi", width: 320)
        XCTAssertLessThan(frame.width, 150)
        XCTAssertGreaterThan(frame.width, 24)
        XCTAssertEqual(frame.maxX, 320, accuracy: 1)
    }

    func testLongBubbleWrapsWithinSeventyEightPercent() async throws {
        let frame = try await measureBubble(text: String(repeating: "This is a long message. ", count: 12), width: 320)
        XCTAssertLessThanOrEqual(frame.width, 320 * 0.78 + 1)
        XCTAssertGreaterThan(frame.height, 60)
        XCTAssertEqual(frame.maxX, 320, accuracy: 1)
    }

    func testBubbleAdaptsToNarrowAndWideViewports() async throws {
        for width: CGFloat in [240, 768] {
            let frame = try await measureBubble(text: String(repeating: "宽度变化后仍然换行。", count: 25), width: width)
            XCTAssertLessThanOrEqual(frame.width, width * 0.78 + 1)
            XCTAssertEqual(frame.maxX, width, accuracy: 1)
        }
    }

    func testToolbarHintOnlyAppearsWhileContentRemainsOnRight() {
        XCTAssertTrue(ChatCompactLayout.showsTrailingHint(contentTrailingX: 700, viewportWidth: 320))
        XCTAssertTrue(ChatCompactLayout.showsTrailingHint(contentTrailingX: 322, viewportWidth: 320))
        XCTAssertFalse(ChatCompactLayout.showsTrailingHint(contentTrailingX: 320.5, viewportWidth: 320))
        XCTAssertFalse(ChatCompactLayout.showsTrailingHint(contentTrailingX: 319, viewportWidth: 320))
        XCTAssertFalse(ChatCompactLayout.showsTrailingHint(contentTrailingX: 200, viewportWidth: 768))
        XCTAssertFalse(ChatCompactLayout.showsTrailingHint(contentTrailingX: .infinity, viewportWidth: 320))
        XCTAssertFalse(ChatCompactLayout.showsTrailingHint(contentTrailingX: 300, viewportWidth: 0))
    }

    private func measureBubble(text: String, width: CGFloat) async throws -> CGRect {
        let probe = UIView()
        let content = ChatTrailingBubbleLayout {
            // 同时挂载正式的内联时间组件，验证 TimelineView 不会把短消息强行撑满。
            ChatInlineTimestampText(text: text, timestamp: ISO8601DateFormatter().string(from: Date()))
                .font(.system(size: 16))
                .padding(.horizontal, ChatCompactLayout.bubbleHorizontalPadding)
                .padding(.vertical, ChatCompactLayout.bubbleVerticalPadding)
                .background(ChatBubbleMeasurement(view: probe))
        }
        .frame(width: width)
        let controller = UIHostingController(rootView: content)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 1_000)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        // 等待 UIKit/SwiftUI 首轮布局；短间隔只用于 XCTest，不改变产品的布局时序。
        for _ in 0..<30 {
            window.layoutIfNeeded()
            if probe.bounds.width > 0 { return probe.convert(probe.bounds, to: window) }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("气泡未完成布局")
        return .zero
    }
}

/// 只在测试中嵌入透明 UIView，测量正式 Layout 分配的最终区域；不向产品加入调试状态。
private struct ChatBubbleMeasurement: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

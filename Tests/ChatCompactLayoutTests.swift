import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 真正挂载 Layout 测量短句、长句、多图换行与吸底待发区，
/// 避免仅断言静态常量却漏掉 SwiftUI 实际布局把短气泡撑满或待发区漂浮的问题。
@MainActor
final class ChatCompactLayoutTests: XCTestCase {
    func testConversationHistoryRowUsesCompactListPaddingAndKeepsItsOwnIconSize() async throws {
        let conversation = ChatConversationSummary(
            id: "conversation-layout", scenarioId: "daily", title: "At the café",
            scenario: "Ordering coffee and asking about the menu", goal: "Practice ordering",
            createdAt: "2026-12-26T09:00:00Z", updatedAt: "2026-12-26T09:05:00Z"
        )
        let probe = UIView()
        let row = ChatConversationRowContent(conversation: conversation)
            .frame(width: 360)
            .background(ChatBubbleMeasurement(view: probe))
        let frame = try await measure(content: row, probe: probe, windowSize: CGSize(width: 360, height: 200))

        XCTAssertEqual(frame.width, 360, accuracy: 1)
        XCTAssertEqual(frame.height, 60, accuracy: 1, "对话行保持由现有 44pt 内容高度和 8pt 上下内距推导出的实际尺寸")
        XCTAssertEqual(Tokens.CompactList.pageGutter, 12)
        XCTAssertEqual(Tokens.CompactList.rowPadding, 12)
        XCTAssertEqual(Tokens.CompactList.groupSpacing, 12)
        XCTAssertEqual(Tokens.CompactList.cardRadius, 14)
        XCTAssertEqual(ChatIconTile(systemName: "bubble.left.and.bubble.right").size, 40)
    }

    /// 验证用户短消息只包裹正文内容并紧贴右侧，不被拉成整行蓝色色块。
    func testShortUserBubbleFitsContentAndAlignsTrailing() async throws {
        let frame = try await measureUserBubble(text: "Hi", width: 320)
        XCTAssertLessThan(frame.width, 160)
        XCTAssertGreaterThan(frame.width, 24)
        XCTAssertEqual(frame.maxX, 320, accuracy: 1)
    }

    /// 验证用户长消息在 80% 宽度内自动折行，并保持右对齐。
    func testLongUserBubbleWrapsWithinEightyPercent() async throws {
        let frame = try await measureUserBubble(
            text: String(repeating: "This is a long message. ", count: 12),
            width: 320
        )
        XCTAssertLessThanOrEqual(frame.width, 320 * 0.80 + 1)
        XCTAssertGreaterThan(frame.height, 60)
        XCTAssertEqual(frame.maxX, 320, accuracy: 1)
    }

    /// 验证用户气泡在窄屏、标准屏与宽屏下均严格遵守 80% 最大宽与右对齐。
    func testUserBubbleAdaptsToMultipleViewports() async throws {
        for width: CGFloat in [240, 320, 393, 768] {
            let frame = try await measureUserBubble(
                text: String(repeating: "宽度变化后仍然换行。", count: 25),
                width: width
            )
            XCTAssertLessThanOrEqual(frame.width, width * 0.80 + 1)
            XCTAssertEqual(frame.maxX, width, accuracy: 1)
        }
    }

    /// 验证 AI 短回复紧贴左侧按内容收缩，长回复在 90% 宽度内折行。
    func testAssistantBubbleFitsShortContentAndWrapsWithinNinetyPercent() async throws {
        let shortFrame = try await measureAssistantBubble(text: "Hello!", width: 320)
        XCTAssertLessThan(shortFrame.width, 180)
        XCTAssertGreaterThan(shortFrame.width, 30)
        XCTAssertEqual(shortFrame.minX, 0, accuracy: 1)

        for width: CGFloat in [240, 320, 393, 768] {
            let longFrame = try await measureAssistantBubble(
                text: String(repeating: "Here is a helpful reply for English practice. ", count: 10),
                width: width
            )
            XCTAssertLessThanOrEqual(longFrame.width, width * 0.90 + 1)
            XCTAssertGreaterThan(longFrame.height, 50)
            XCTAssertEqual(longFrame.minX, 0, accuracy: 1)
        }
    }

    /// 验证尾巴、组位辅角、RTL 镜像及极窄框降级都使用同一个封闭轮廓。
    func testBubbleTailMirrorsAndGroupPositionsKeepStableGeometry() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let user = ChatBubbleShape(isUser: true).path(in: rect)
        let assistant = ChatBubbleShape(isUser: false).path(in: rect)
        let rtlUser = ChatBubbleShape(isUser: true, direction: .rightToLeft).path(in: rect)

        // 选在短尾内部、普通 8pt 和 18pt 圆角之外，避免把曲线边界当作尾巴内部。
        // 左右用同一对镜像点，才能验证改变排版方向后，尾巴确实从一侧移到了另一侧。
        let rightTail = CGPoint(x: rect.maxX - 1.5, y: rect.maxY - 2)
        let leftTail = CGPoint(x: rect.minX + 1.5, y: rightTail.y)
        XCTAssertTrue(user.contains(rightTail))
        XCTAssertFalse(user.contains(leftTail))
        XCTAssertTrue(assistant.contains(leftTail))
        XCTAssertFalse(assistant.contains(rightTail))
        XCTAssertTrue(rtlUser.contains(leftTail))
        XCTAssertFalse(rtlUser.contains(rightTail))

        let first = ChatBubbleShape(isUser: true, position: .first).path(in: rect)
        let middle = ChatBubbleShape(isUser: true, position: .middle).path(in: rect)
        let last = ChatBubbleShape(isUser: true, position: .last).path(in: rect)
        let rtlLast = ChatBubbleShape(isUser: true, position: .last, direction: .rightToLeft).path(in: rect)
        XCTAssertFalse(first.contains(rightTail), "组首没有尾巴")
        XCTAssertFalse(middle.contains(rightTail), "组中没有尾巴")
        XCTAssertTrue(last.contains(rightTail), "组末保留短尾")
        XCTAssertTrue(rtlLast.contains(leftTail), "从右向左排版时，组末短尾在左侧")
        XCTAssertFalse(rtlLast.contains(rightTail))

        // 组末要给短尾留出 6pt，正文右边界是 194 而不是 200。
        // 从各自正文右边界向内取 2pt，才能在同一相对位置比较两种上圆角。
        let upperCorner = CGPoint(x: rect.maxX - 2, y: rect.minY + 6)
        let lastUpperCorner = CGPoint(x: upperCorner.x - Tokens.Radius.bubbleTail, y: upperCorner.y)
        XCTAssertFalse(first.contains(upperCorner), "组首上角保持 18pt 主角")
        XCTAssertTrue(middle.contains(upperCorner), "组中上角采用 8pt 辅角")
        XCTAssertTrue(last.contains(lastUpperCorner), "组末与上一条相连处采用 8pt 辅角")
        XCTAssertFalse(ChatBubbleShape(isUser: true, position: .single).inset(by: 1).path(in: rect).isEmpty)
        XCTAssertFalse(ChatBubbleShape(isUser: true).path(in: CGRect(x: 0, y: 0, width: 12, height: 9)).isEmpty)
        XCTAssertTrue(ChatBubbleShape(isUser: true).path(in: .zero).isEmpty)
    }

    /// 直接量路径边界，不依赖设备的刷新率或弹簧落在哪一帧。用非零原点也能检查镜像轴。
    func testBubbleMorphRecessMovesOnlyTheSpeakerEdge() {
        let rect = CGRect(x: 12, y: 8, width: 160, height: 80)
        var user = ChatBubbleShape(isUser: true)
        var assistant = ChatBubbleShape(isUser: false)
        let samples: [(progress: CGFloat, outgoing: CGFloat, incoming: CGFloat)] = [
            (0, 4, 0), (0.5, 2, 4), (1, 0, 0), (0.5, 2, 4), (0, 4, 0)
        ]
        // 和 SwiftUI 一样写入 animatableData，再反向走一遍。建议开合的两个终点都应恢复完整轮廓。
        for sample in samples {
            user.animatableData = sample.progress
            assistant.animatableData = sample.progress
            let outgoing = user.path(in: rect).boundingRect
            let incoming = assistant.path(in: rect).boundingRect
            XCTAssertEqual(outgoing.minX, rect.minX, accuracy: 0.01)
            XCTAssertEqual(outgoing.maxX, rect.maxX - sample.outgoing, accuracy: 0.01)
            XCTAssertEqual(incoming.minX, rect.minX + sample.incoming, accuracy: 0.01)
            XCTAssertEqual(incoming.maxX, rect.maxX, accuracy: 0.01)
        }
    }

    func testBubbleMorphClampsSpringOvershootToEndpointPaths() {
        let rect = CGRect(x: 0, y: 0, width: 160, height: 80)
        for isUser in [true, false] {
            // 比较整条路径，避免只检查外框而漏掉过冲时尾巴或圆角的变形。
            func path(_ progress: CGFloat) -> Path {
                ChatBubbleShape(isUser: isUser, progress: progress).path(in: rect)
            }
            XCTAssertEqual(path(-0.2), path(0))
            XCTAssertEqual(path(1.2), path(1))
        }
    }

    func testTinyBubbleUsesSmallRoundedRectangleWithoutMorphOrTail() {
        // 高度只有 9pt，连两个 8pt 辅角都放不下，半径只能取短边的一半。
        let rect = CGRect(x: 3, y: 5, width: 12, height: 9)
        let expected = RoundedRectangle(cornerRadius: 4.5, style: .continuous).path(in: rect)
        for progress in [CGFloat(0), 0.5, 1] {
            XCTAssertEqual(ChatBubbleShape(isUser: true, progress: progress).path(in: rect), expected)
        }
    }

    func testBubbleInnerBorderFollowsFillDuringMorph() {
        let rect = CGRect(x: 12, y: 8, width: 160, height: 80)
        for isUser in [true, false] {
            for progress in [CGFloat(0), 0.5, 1] {
                // strokeBorder 先内缩半个线宽。填充和描边要在同一进度、同一侧保留短尾，
                // 否则在动画途中就会出现一条与填充脱开的边线。
                let shape = ChatBubbleShape(isUser: isUser, direction: .rightToLeft, progress: progress)
                let fill = shape.path(in: rect).boundingRect
                let border = shape.inset(by: 0.5).path(in: rect)
                let expected = fill.insetBy(dx: 0.5, dy: 0.5)
                XCTAssertEqual(border.boundingRect.minX, expected.minX, accuracy: 0.01)
                XCTAssertEqual(border.boundingRect.maxX, expected.maxX, accuracy: 0.01)
                XCTAssertEqual(border.boundingRect.minY, expected.minY, accuracy: 0.01)
                XCTAssertEqual(border.boundingRect.maxY, expected.maxY, accuracy: 0.01)
                let tailX = isUser ? expected.minX + 1.5 : expected.maxX - 1.5
                XCTAssertTrue(border.contains(CGPoint(x: tailX, y: expected.maxY - 2)))
            }
        }
    }

    /// 隐藏重复用户文案和转写占位按实际画出的相邻气泡分组，失败轮不产生幽灵 AI 气泡。
    func testBubbleGroupingUsesOnlyVisibleAdjacentMessages() {
        var first = ChatTurnState(text: "one", key: UUID())
        var second = ChatTurnState(text: "two", key: UUID())
        first.hidesUserMessage = true
        second.hidesUserMessage = true
        XCTAssertEqual(ChatBubbleGrouping.position(at: 0, speaker: .assistant, turns: [first, second]), .first)
        XCTAssertEqual(ChatBubbleGrouping.position(at: 1, speaker: .assistant, turns: [first, second]), .last)

        second.status = .failed
        XCTAssertEqual(ChatBubbleGrouping.position(at: 0, speaker: .assistant, turns: [first, second]), .single)
        XCTAssertEqual(ChatBubbleGrouping.position(at: 1, speaker: .assistant, turns: [first, second]), .single)
        XCTAssertEqual(ChatBubbleGrouping.position(at: 1, speaker: .user, turns: [first, second]), .single)

        first.isTranscribing = true
        first.hidesUserMessage = false
        XCTAssertEqual(ChatBubbleGrouping.position(at: 0, speaker: .assistant, turns: [first, second]), .single)
    }

    /// 验证已发图片自动换行布局：1 张 80×80 不会撑宽，3 张在窄容器内自动折成两行。
    func testPhotoWrapLayoutKeepsSinglePhotoCompactAndWrapsMultiplePhotos() async throws {
        let single = try await measurePhotoGrid(count: 1, maxWidth: 260)
        XCTAssertEqual(single.width, 80, accuracy: 1)
        XCTAssertEqual(single.height, 80, accuracy: 1)

        // 220pt 宽只能放 2 张（80 + 8 + 80 = 168），第 3 张必须换到第二行（80 + 8 + 80 = 168 高）。
        let wrapped = try await measurePhotoGrid(count: 3, maxWidth: 220)
        XCTAssertEqual(wrapped.width, 168, accuracy: 1)
        XCTAssertEqual(wrapped.height, 168, accuracy: 1)
    }

    /// 验证待发图片区在短对话时吸底贴近输入框，在长对话时紧跟最后一条消息向下延展。
    func testPinnedDraftSticksToBottomForShortChatAndFlowsForLongChat() async throws {
        let viewportHeight: CGFloat = 500
        let insets = EdgeInsets(top: 8, leading: 16, bottom: 14, trailing: 16)

        // 短对话：消息高 80，待发区高 110，远小于 500pt 视口，待发区应吸到视口底端附近（500 - 14 = 486）。
        let shortResult = try await measurePinnedDraft(
            viewportHeight: viewportHeight,
            messageHeight: 80,
            draftHeight: 110,
            insets: insets
        )
        XCTAssertEqual(shortResult.container.height, viewportHeight, accuracy: 2)
        XCTAssertEqual(shortResult.draft.maxY, viewportHeight - insets.bottom, accuracy: 2)

        // 长对话：消息高 620，超过视口高度，待发区应位于消息下方，而非覆盖或强行卡在首屏。
        let longResult = try await measurePinnedDraft(
            viewportHeight: viewportHeight,
            messageHeight: 620,
            draftHeight: 110,
            insets: insets
        )
        XCTAssertGreaterThan(longResult.container.height, viewportHeight)
        XCTAssertGreaterThanOrEqual(longResult.draft.minY, insets.top + 620 + Tokens.Spacing.sm - 1)
    }

    /// 验证「显示回复翻译」占位开关默认关闭并可持久化，且不改动自动朗读默认开启与回复语言默认仅英文。
    func testReplyTranslationPreferenceDefaultsFalseWithoutChangingAutoReadOrLanguage() {
        let suite = "chat-compact-layout-tests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("无法创建独立测试 UserDefaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let preferences = ChatReplyPreferences(defaults: defaults)
        XCTAssertFalse(preferences.showReplyTranslation)
        XCTAssertTrue(preferences.autoReadReplies)
        XCTAssertEqual(preferences.language, .english)

        preferences.showReplyTranslation = true
        let restored = ChatReplyPreferences(defaults: defaults)
        XCTAssertTrue(restored.showReplyTranslation)
        XCTAssertTrue(restored.autoReadReplies)
        XCTAssertEqual(restored.language, .english)
    }

    private func measureUserBubble(text: String, width: CGFloat) async throws -> CGRect {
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
        return try await measure(content: content, probe: probe, windowSize: CGSize(width: width, height: 1_000))
    }

    private func measureAssistantBubble(text: String, width: CGFloat) async throws -> CGRect {
        let probe = UIView()
        let content = ChatLeadingBubbleLayout {
            ChatInlineTimestampText(text: text, timestamp: ISO8601DateFormatter().string(from: Date()))
                .font(.system(size: 16))
                .padding(.horizontal, ChatCompactLayout.bubbleHorizontalPadding)
                .padding(.vertical, ChatCompactLayout.bubbleVerticalPadding)
                .background(ChatBubbleMeasurement(view: probe))
        }
        .frame(width: width)
        return try await measure(content: content, probe: probe, windowSize: CGSize(width: width, height: 1_000))
    }

    private func measurePhotoGrid(count: Int, maxWidth: CGFloat) async throws -> CGRect {
        let probe = UIView()
        let content = ChatPhotoWrapLayout(spacing: ChatCompactLayout.photoGridSpacing) {
            ForEach(0..<count, id: \.self) { _ in
                Color.clear
                    .frame(width: ChatCompactLayout.photoThumbSize, height: ChatCompactLayout.photoThumbSize)
            }
        }
        .background(ChatBubbleMeasurement(view: probe))
        .frame(maxWidth: maxWidth, alignment: .leading)
        return try await measure(content: content, probe: probe, windowSize: CGSize(width: maxWidth, height: 600))
    }

    private func measurePinnedDraft(viewportHeight: CGFloat, messageHeight: CGFloat,
                                    draftHeight: CGFloat, insets: EdgeInsets) async throws -> (container: CGRect, draft: CGRect) {
        let containerProbe = UIView()
        let draftProbe = UIView()
        // 放进真实 ScrollView 中测量，完全复现聊天详情页的无上限垂直提案环境。
        let content = ScrollView {
            ChatPinnedDraftStack(
                viewportHeight: viewportHeight,
                pinsDraftToBottom: true,
                contentInsets: insets
            ) {
                Color.clear.frame(height: messageHeight)
            } draft: {
                Color.clear
                    .frame(height: draftHeight)
                    .background(ChatBubbleMeasurement(view: draftProbe))
            }
            .background(ChatBubbleMeasurement(view: containerProbe))
        }
        .frame(width: 360, height: viewportHeight)
        .ignoresSafeArea()

        let controller = UIHostingController(rootView: content)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 360, height: viewportHeight)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        for _ in 0..<30 {
            window.layoutIfNeeded()
            if containerProbe.bounds.height > 0 && draftProbe.bounds.height > 0 {
                // 使用相对容器左上角的坐标，彻底避免窗口安全区或居中排版造成的绝对 Y 偏移。
                let draftInContainer = draftProbe.convert(draftProbe.bounds, to: containerProbe)
                return (containerProbe.bounds, draftInContainer)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("吸底待发区未完成布局")
        return (.zero, .zero)
    }

    private func measure<V: View>(content: V, probe: UIView, windowSize: CGSize) async throws -> CGRect {
        let controller = UIHostingController(rootView: content)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: windowSize)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        // 等待 UIKit/SwiftUI 首轮布局；短间隔只用于 XCTest，不改变产品的布局时序。
        for _ in 0..<30 {
            window.layoutIfNeeded()
            if probe.bounds.width > 0 && probe.bounds.height > 0 {
                return probe.convert(probe.bounds, to: window)
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("被测视图未完成布局")
        return .zero
    }
}

/// 只在测试中嵌入透明 UIView，测量正式 Layout 分配的最终区域；不向产品加入调试状态。
private struct ChatBubbleMeasurement: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

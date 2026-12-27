import SwiftUI
import UIKit

/// 集中存放聊天页的尺寸与比例常量，单位均为 iOS 逻辑点（pt）。
/// 把这些数字放在同一个枚举里，页面代码和单元测试都能直接读取，改一处即可同步生效。
enum ChatCompactLayout {
    /// 用户气泡最多占据聊天内容宽度的 80%，对应原型 `.mine { max-width: 80% }`。
    static let bubbleWidthRatio: CGFloat = 0.80
    /// AI 回复气泡最多占据聊天内容宽度的 90%，对应原型 `.message { max-width: 90% }`。
    static let assistantBubbleWidthRatio: CGFloat = 0.90
    /// 气泡内部左右留白，对应原型 `padding: 13px 15px` 中的水平值。
    static let bubbleHorizontalPadding: CGFloat = 15
    /// 气泡内部上下留白，对应原型 `padding: 13px 15px` 中的垂直值。
    static let bubbleVerticalPadding: CGFloat = 13
    /// 输入框最小高度保持 45pt，确保手指容易点中，也与按住说话胶囊等高对齐。
    static let composerHeight: CGFloat = 45
    /// 单行 UIKit 文本框另有 20pt 上下留白；不超过 72pt 时仍可安全使用胶囊背景。
    static let singleLineComposerMaximumHeight: CGFloat = 72
    /// 文字输入框圆角（20pt），对应原型 `.compose textarea { border-radius: 20px }`。
    static let composerRadius: CGFloat = 20
    /// 已发/待发图片缩略图边长（80×80pt）与间距（8pt），对应原型 `.photoThumb` / `.photoGrid`。
    static let photoThumbSize: CGFloat = 80
    static let photoGridSpacing: CGFloat = 8
    /// 次要说明文字基于 Speaker 主文字色的不透明度；浅色白底/灰底和深色底都能保持清晰对比度。
    static let secondaryTextOpacity: Double = 0.62

    /// 根据当前可用宽度计算用户气泡的最大宽度；`max(0, ...)` 防止极端情况下出现负数。
    static func bubbleWidth(available: CGFloat) -> CGFloat {
        max(0, available) * bubbleWidthRatio
    }

    /// 根据当前可用宽度计算 AI 回复气泡的最大宽度（占可用宽度的 90%）。
    static func assistantBubbleWidth(available: CGFloat) -> CGFloat {
        max(0, available) * assistantBubbleWidthRatio
    }
}

/// 当前消息在同侧相邻消息中的位置，用于选择主圆角、辅圆角和短尾。
enum ChatBubblePosition: Hashable {
    case single
    case first
    case middle
    case last

    /// 只有独立气泡和组末气泡需要预留尾巴的宽度。
    var hasTail: Bool { self == .single || self == .last }
}

/// 一轮最多含一条用户消息和一条 AI 消息；只检查直接相邻轮次，不跨隐藏或占位轮。
enum ChatBubbleGrouping {
    enum Speaker: Equatable { case user, assistant }

    static func position(at index: Int, speaker: Speaker, turns: [ChatTurnState]) -> ChatBubblePosition {
        guard turns.indices.contains(index) else { return .single }
        let turn = turns[index]
        guard canJoinGroup(turn) else { return .single }
        let current = speakers(in: turn)
        guard let item = current.firstIndex(of: speaker) else { return .single }
        // 同轮另一侧气泡总是紧邻当前消息；只有位于这一轮的边缘时才查看相邻轮次。
        let before = item == 0 && index > 0 && canJoinGroup(turns[index - 1])
            ? speakers(in: turns[index - 1]).last == speaker
            : false
        let after = item == current.count - 1 && index + 1 < turns.count && canJoinGroup(turns[index + 1])
            ? speakers(in: turns[index + 1]).first == speaker
            : false
        switch (before, after) {
        case (false, false): return .single
        case (false, true): return .first
        case (true, true): return .middle
        case (true, false): return .last
        }
    }

    private static func canJoinGroup(_ turn: ChatTurnState) -> Bool {
        !turn.isTranscribing && turn.status != .failed
    }

    private static func speakers(in turn: ChatTurnState) -> [Speaker] {
        var result: [Speaker] = []
        if !turn.hidesUserMessage || turn.status == .failed { result.append(.user) }
        if !turn.isTranscribing && turn.status != .failed { result.append(.assistant) }
        return result
    }
}

/// 右对齐用户气泡的自定义 SwiftUI Layout。
/// 外层容器占满整行宽度，但子视图（气泡本身）最多只获得 80% 宽度，
/// 这样短消息（如 "Hi"）只包住文字本身，不会被拉成一整条蓝色色块；长消息则自动在 80% 处换行。
struct ChatTrailingBubbleLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let bubble = subviews.first else { return .zero }
        let width = proposal.width ?? bubble.sizeThatFits(.unspecified).width / ChatCompactLayout.bubbleWidthRatio
        let size = bubble.sizeThatFits(ProposedViewSize(width: ChatCompactLayout.bubbleWidth(available: width), height: nil))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bubble = subviews.first else { return }
        let proposed = ProposedViewSize(width: ChatCompactLayout.bubbleWidth(available: bounds.width), height: nil)
        // 锚点选 `.topTrailing`，表示把气泡右上角对齐到行容器的右上角。
        bubble.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: proposed)
    }
}

/// 左对齐 AI 回复气泡的自定义 SwiftUI Layout。
/// 工作原理与用户气泡对称：外层占满整行，内部气泡最多获得 90% 宽度并紧贴左侧摆放，
/// 短消息按实际内容宽度收缩，长消息在 90% 边界处自动折行。
struct ChatLeadingBubbleLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let bubble = subviews.first else { return .zero }
        let width = proposal.width ?? bubble.sizeThatFits(.unspecified).width / ChatCompactLayout.assistantBubbleWidthRatio
        let size = bubble.sizeThatFits(ProposedViewSize(width: ChatCompactLayout.assistantBubbleWidth(available: width), height: nil))
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let bubble = subviews.first else { return }
        let proposed = ProposedViewSize(width: ChatCompactLayout.assistantBubbleWidth(available: bounds.width), height: nil)
        // 锚点选 `.topLeading`，把气泡左上角对齐到行容器的左上角。
        bubble.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: proposed)
    }
}

/// 只画一次右尾路径，再按实际排版方向镜像。尾巴在原有 15pt 横向留白内，
/// 不给正文额外加宽，也不对整条消息做 clipShape（操作行有负边距）。
struct ChatBubbleShape: InsettableShape {
    let isUser: Bool
    var position: ChatBubblePosition = .single
    var direction: LayoutDirection = .leftToRight
    var insetAmount: CGFloat = 0

    // 默认 1 是 G2 的原始轮廓。SwiftUI 只插值这个数，`inset(by:)` 会把它一起复制给描边。
    var progress: CGFloat = 1
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    /// strokeBorder 会先缩进半个线宽；内侧柔光还会再缩进外线的宽度，所以要累加。
    func inset(by amount: CGFloat) -> ChatBubbleShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        // 内描边会从两侧缩进；已没有可绘制空间时，返回空路径而不是翻转矩形。
        guard !rect.isEmpty, rect.width > 2 * insetAmount, rect.height > 2 * insetAmount else { return Path() }
        let box = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let tail = Tokens.Radius.bubbleTail
        guard min(box.width, box.height) >= 4 * tail else {
            let radius = min(Tokens.Radius.bubbleAuxiliary, min(box.width, box.height) / 2)
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: box)
        }
        let hasTail = position.hasTail
        let left = box.minX, top = box.minY, bottom = box.maxY
        // 圆角沿用 G2 的原始宽度计算，不随形变缩小；没有尾巴的组位不扣 6pt。
        let originalSide = box.maxX - (hasTail ? tail : 0)
        let limit = min(originalSide - left, box.height) / 2
        let main = min(limit, max(0, Tokens.Radius.bubble - insetAmount))
        let auxiliary = min(limit, max(0, Tokens.Radius.bubbleAuxiliary - insetAmount))
        let upper = position == .first || position == .single ? main : auxiliary
        let lower = position == .first || position == .middle ? auxiliary : main

        // 用户从内收回到 G2；建议展开和收起都是 G2，只有途中内收，反向时沿原路径返回。
        // 弹簧即使过冲也不会越过原来的边界；窄气泡还要给圆角和尾根留空间。
        let t = min(1, max(0, progress))
        let recess = isUser ? 4 * (1 - t) : 16 * t * (1 - t)
        let clearance = max(0, originalSide - left - main - max(upper, hasTail ? tail : lower))
        let shift = min(recess, clearance)
        let outer = box.maxX - shift
        let side = originalSide - shift

        var path = Path()
        path.move(to: CGPoint(x: left + main, y: top))
        path.addArc(tangent1End: CGPoint(x: side, y: top),
                    tangent2End: CGPoint(x: side, y: bottom), radius: upperRadius)
        if position.hasTail {
            // 从竖直侧边平滑向外弯，尖端保留一小段圆弧，然后水平汇入底边。
            // 两段曲线在尖端共享竖直切线；内描边不会像外贴三角那样产生尖锐斜接。
            path.addLine(to: CGPoint(x: side, y: bottom - 2 * tail))
            path.addCurve(to: CGPoint(x: outer, y: bottom - tail * 0.2),
                          control1: CGPoint(x: side, y: bottom - tail * 0.7),
                          control2: CGPoint(x: outer, y: bottom - tail * 0.5))
            path.addCurve(to: CGPoint(x: side - tail, y: bottom),
                          control1: CGPoint(x: outer, y: bottom),
                          control2: CGPoint(x: side, y: bottom))
        } else {
            path.addArc(tangent1End: CGPoint(x: side, y: bottom),
                        tangent2End: CGPoint(x: left, y: bottom), radius: lower)
        }
        path.addArc(tangent1End: CGPoint(x: left, y: bottom),
                    tangent2End: CGPoint(x: left, y: top), radius: main)
        path.addArc(tangent1End: CGPoint(x: left, y: top),
                    tangent2End: CGPoint(x: side, y: top), radius: main)
        path.closeSubpath()

        // 以矩形中轴翻转而不是以原点翻转，带偏移的背景与内描边也能正确对齐。
        let tailOnRight = isUser == (direction == .leftToRight)
        return tailOnRight ? path : path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * box.midX, ty: 0))
    }
}

/// 类似网页 `display: flex; flex-wrap: wrap` 的自动换行流式布局，用于用户气泡内的已发图片缩略图。
/// 相比 `LazyVGrid(.adaptive)`，它不会在只有 1 张 80×80 图片时把气泡强行撑满 80% 宽度，
/// 而是精确按照实际排列出的最宽一行计算自身宽度，同时在窄屏下自动折到下一行。
struct ChatPhotoWrapLayout: Layout {
    var spacing: CGFloat = ChatCompactLayout.photoGridSpacing

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var currentRowWidth: CGFloat = 0
        var currentRowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0
        var totalHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            // 如果本行已经有元素且再加上当前图会超出最大宽度，就先结算当前行并换到下一行。
            if currentRowWidth > 0 && currentRowWidth + spacing + size.width > maxWidth {
                totalWidth = max(totalWidth, currentRowWidth)
                totalHeight += currentRowHeight + spacing
                currentRowWidth = size.width
                currentRowHeight = size.height
            } else {
                currentRowWidth += (currentRowWidth > 0 ? spacing : 0) + size.width
                currentRowHeight = max(currentRowHeight, size.height)
            }
        }
        totalWidth = max(totalWidth, currentRowWidth)
        totalHeight += currentRowHeight
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var cursorX = bounds.minX
        var cursorY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursorX > bounds.minX && cursorX + size.width > bounds.maxX + 0.5 {
                cursorX = bounds.minX
                cursorY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: cursorX, y: cursorY),
                          anchor: .topLeading,
                          proposal: ProposedViewSize(size))
            cursorX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 统一的圆角浅蓝底图标块（默认 40×40pt、圆角 13pt），用于对话列表、场景选择与对话选项行。
/// 色彩严格取自 Speaker 令牌的 `surfaceBlue` 底色与 `primary` 图标色，深浅外观自动适配。
struct ChatIconTile: View {
    let systemName: String
    var size: CGFloat = 40
    var cornerRadius: CGFloat = 13
    var iconSize: CGFloat = 18

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(Tokens.Colors.primary)
            .frame(width: size, height: size)
            .background(Tokens.Colors.surfaceBlue,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// 消息区与待发附件区的自定义垂直布局（供 `ChatPinnedDraftStack` 在 `ScrollView` 内使用）。
/// 在 `ScrollView` 中 SwiftUI 会传入无上限高度提案，普通 `Spacer` 无法把底部视图真正推到视口底端；
/// 这里显式比较「自然内容高度」与「最小视口内容高度」，从而同时满足：
/// - 短对话时：容器至少占满一屏，把待发图片区精确贴在底部紧挨输入栏；
/// - 长对话时：容器按自然高度延展，待发图片区紧跟最后一条消息随列表一起滚动。
private struct ChatPinnedDraftLayout: Layout {
    let minContentHeight: CGFloat
    let spacing: CGFloat
    let pinsDraftToBottom: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        guard subviews.count >= 2 else {
            return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: nil)) ?? .zero
        }
        let messageSize = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let draftSize = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
        let naturalHeight = messageSize.height + (pinsDraftToBottom ? spacing : 0) + draftSize.height
        let finalHeight = pinsDraftToBottom ? max(naturalHeight, minContentHeight) : naturalHeight
        return CGSize(width: width, height: finalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2 else {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                                  proposal: ProposedViewSize(width: bounds.width, height: nil))
            return
        }
        let childProposal = ProposedViewSize(width: bounds.width, height: nil)
        let messageSize = subviews[0].sizeThatFits(childProposal)
        // 消息区始终从顶部开始排版。
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY),
                          anchor: .topLeading,
                          proposal: childProposal)
        if pinsDraftToBottom {
            // 有待发内容时：短对话贴紧视口底端，长对话因 bounds.height == naturalHeight 而正好紧跟消息下方。
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.maxY),
                              anchor: .bottomLeading,
                              proposal: childProposal)
        } else {
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + messageSize.height),
                              anchor: .topLeading,
                              proposal: childProposal)
        }
    }
}

/// 消息区 + 待发附件区的吸底排布容器。
/// - 当 `pinsDraftToBottom` 为 `true`（存在待发图片或重发草稿）且上方消息较短时，
///   内部布局会至少撑满当前滚动视口高度，让待发图片区自然贴在滚动区底部、紧挨输入栏；
/// - 当上方消息超过一屏时，容器随内容自然增高，待发图片区排在最后一条消息下方并随列表滚动。
struct ChatPinnedDraftStack<Messages: View, Draft: View>: View {
    let viewportHeight: CGFloat
    let pinsDraftToBottom: Bool
    let contentInsets: EdgeInsets
    @ViewBuilder let messages: () -> Messages
    @ViewBuilder let draft: () -> Draft

    init(viewportHeight: CGFloat,
         pinsDraftToBottom: Bool,
         contentInsets: EdgeInsets = EdgeInsets(top: 8, leading: 16, bottom: 14, trailing: 16),
         @ViewBuilder messages: @escaping () -> Messages,
         @ViewBuilder draft: @escaping () -> Draft) {
        self.viewportHeight = viewportHeight
        self.pinsDraftToBottom = pinsDraftToBottom
        self.contentInsets = contentInsets
        self.messages = messages
        self.draft = draft
    }

    var body: some View {
        let minContentHeight = max(0, viewportHeight - contentInsets.top - contentInsets.bottom)
        ChatPinnedDraftLayout(
            minContentHeight: minContentHeight,
            spacing: Tokens.Spacing.sm,
            pinsDraftToBottom: pinsDraftToBottom
        ) {
            messages()
            draft()
        }
        .padding(contentInsets)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// 用一段 Text 排版正文与时间，时间能接在最后一行，不会被独立 HStack 推到另一列。
/// 只有时间有链接：点正文仍可选择文字，点时间在短格式和精确到秒的格式之间切换。
struct ChatInlineTimestampText: View {
    let text: String
    let timestamp: String
    var color: Color = Tokens.Colors.textPrimary
    // 系统可能用 tint 覆盖 AttributedString 的链接颜色，两处必须用同一个通过对比校验的值。
    var timeColor: Color = Tokens.Colors.textPrimary
    @State private var expanded = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            (Text(text) + Text(text.isEmpty ? "" : "  ") + Text(timeLink(now: context.date)))
                .foregroundStyle(color)
                .tint(timeColor)
                // 4pt 额外行距在 16pt 正文下接近原型的 1.53 倍行高，多行英文更易阅读。
                .lineSpacing(4)
                .textSelection(.enabled)
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme == "chat-timestamp" else { return .systemAction }
                    expanded.toggle()
                    return .handled
                })
                .accessibilityAction(named: expanded ? "收起时间" : "展开完整时间") { expanded.toggle() }
        }
    }

    private func timeLink(now: Date) -> AttributedString {
        var value = AttributedString(ChatTimestamp.text(timestamp, now: now, expanded: expanded))
        value.font = .system(size: 11)
        value.foregroundColor = timeColor
        value.link = URL(string: "chat-timestamp://toggle")
        return value
    }
}

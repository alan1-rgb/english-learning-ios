import SwiftUI

/// 把可测试的尺寸规则集中起来。这里的数值对应移动端聊天规格，单位是 iOS 的点。
enum ChatCompactLayout {
    static let bubbleWidthRatio: CGFloat = 0.78
    static let bubbleHorizontalPadding: CGFloat = 12
    static let bubbleVerticalPadding: CGFloat = 8
    static let composerHeight: CGFloat = 45
    static let composerRadius: CGFloat = 22.5

    /// 几何测量在首次布局时可能尚未完成；只有确实还有内容在右侧时才显示引导。
    static func showsTrailingHint(contentTrailingX: CGFloat, viewportWidth: CGFloat) -> Bool {
        viewportWidth > 0 && contentTrailingX.isFinite && contentTrailingX > viewportWidth + 1
    }

    static func bubbleWidth(available: CGFloat) -> CGFloat {
        max(0, available) * bubbleWidthRatio
    }
}

/// 外层占据整行，内部只按实际内容占宽；短消息不会因为右对齐而被拉成大色块。
/// 使用 Layout 而非固定屏幕宽度，所以分屏、旋转和大字体换行都按当前可用空间计算。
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
        bubble.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing, proposal: proposed)
    }
}

/// 末尾的真实坐标会随横向滚动改变；不用猜测按钮总宽度，也不用依赖固定设备尺寸。
private struct ChatToolbarTrailingKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ChatCompactToolbar<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var contentTrailingX: CGFloat = 0
    @Namespace private var scrollSpace

    var body: some View {
        GeometryReader { viewport in
            let showsHint = ChatCompactLayout.showsTrailingHint(
                contentTrailingX: contentTrailingX, viewportWidth: viewport.size.width
            )
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    content()
                }
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 12)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: ChatToolbarTrailingKey.self,
                                               value: geometry.frame(in: .named(scrollSpace)).maxX)
                    }
                }
            }
            .coordinateSpace(name: scrollSpace)
            .onPreferenceChange(ChatToolbarTrailingKey.self) { contentTrailingX = $0 }
            .overlay(alignment: .trailing) {
                if showsHint {
                    // 渐隐与箭头只作视觉提示，不拦截下面的横向拖动或按钮点击。
                    LinearGradient(colors: [Tokens.Colors.background.opacity(0), Tokens.Colors.background],
                                   startPoint: .leading, endPoint: .trailing)
                        .frame(width: 30)
                        .overlay(alignment: .trailing) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Tokens.Colors.textSecondary)
                                .padding(.trailing, 3)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: 44)
        .font(.system(size: 13))
        .buttonStyle(.plain)
        .background(Tokens.Colors.background)
        .accessibilityIdentifier("chat.compactToolbar")
    }
}

/// 用一段 Text 排版正文与时间，时间能接在最后一行，不会被独立 HStack 推到另一列。
/// 只有时间有链接：点正文仍可选择文字，点时间在短格式和精确到秒的格式之间切换。
struct ChatInlineTimestampText: View {
    let text: String
    let timestamp: String
    var color: Color = Tokens.Colors.textPrimary
    @State private var expanded = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            (Text(text) + Text(text.isEmpty ? "" : "  ") + Text(timeLink(now: context.date)))
                .foregroundStyle(color)
                .tint(color.opacity(0.5))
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
        value.foregroundColor = color.opacity(0.5)
        value.link = URL(string: "chat-timestamp://toggle")
        return value
    }
}

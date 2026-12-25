import SwiftUI

/// 首页与练习中心共用的次要前景色。
/// 直接基于 Speaker 的 textPrimary 令牌取 72% 不透明度，浅色和深色模式下都能保持足够对比度，
/// 同时不改动全局 Tokens.swift 的实测色值定义。
enum LearningPalette {
    static let secondaryText = Tokens.Colors.textPrimary.opacity(0.72)
}

/// 网格只负责排版，两个页面从 HubRoute 读取同一个有序清单。
/// 这里的高度是下限，允许辅助字号把按钮撑高，不能用固定高度裁掉文字。
struct PracticeGridLayout {
    let expanded: Bool
    let large: Bool

    var columns: Int { expanded ? (large ? 1 : 2) : 4 }
    var spacing: CGFloat { expanded ? 12 : 8 }
    var minimumHeight: CGFloat { expanded ? (large ? 62 : 120) : 88 }
    var tileSize: CGFloat { expanded ? 46 : 39 }
}

struct PracticeEntryGrid: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let expanded: Bool
    let open: (HubRoute) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = PracticeGridLayout(expanded: expanded, large: typeSize >= .xxLarge)
        let column = GridItem(.flexible(minimum: 0), spacing: layout.spacing)
        LazyVGrid(columns: Array(repeating: column, count: layout.columns), spacing: layout.spacing) {
            ForEach(HubRoute.quickEntries) { route in
                Button { open(route) } label: {
                    VStack(spacing: expanded ? 9 : 7) {
                        LearningTile(symbol: route.symbol, size: layout.tileSize, radius: expanded ? 13 : 14)
                        if expanded {
                            Text(route.title)
                                .font(.body.weight(.medium))
                        } else {
                            // 首页 4 列快捷入口使用 designFont 跟随系统动态字号缩放，
                            // 并限制单行且允许适度缩窄字号，防止辅助大字号把两字标签折成两行。
                            Text(route.title)
                                .designFont(13.76, relativeTo: .subheadline, weight: .medium)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    // 练习中心 2x2 卡片按原型四边留出 16pt 内边距，避免大字号贴边；首页 4 列保留 4pt 水平呼吸空间。
                    .padding(.vertical, expanded ? 16 : 0)
                    .padding(.horizontal, expanded ? 16 : 4)
                    .frame(maxWidth: .infinity, minHeight: layout.minimumHeight)
                    .background(palette.card.color, in: RoundedRectangle(cornerRadius: expanded ? 19 : 17))
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier((expanded ? "hub.practice." : "home.quick.") + route.rawValue)
            }
        }
    }
}

/// 统一按压反馈。缩放的是按钮内容，外层点击矩形不变，网格空隙不属于按钮。
/// 动效收口至方案 B `Tokens.Motion.snappy`，并在系统开启「减弱动态效果」时关闭缩放与弹簧动画。
struct LearningPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(AppMotionPolicy.pressScale(
                isPressed: configuration.isPressed,
                reduceMotion: reduceMotion,
                pressedScale: 0.96
            ))
            .appAnimation(Tokens.Motion.snappy, value: configuration.isPressed, reduceMotion: reduceMotion)
            .contentShape(Rectangle())
    }
}

struct LearningTile: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let symbol: String
    var size: CGFloat = 40
    var radius: CGFloat = 13

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 22))
            .foregroundStyle(palette.accentText.color)
            .frame(width: size, height: size)
            .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: radius))
            .accessibilityHidden(true)
    }
}

/// 只有右侧文字和箭头组成按钮，标题及中间的空隙不会触发导航。
struct LearningSectionTitle: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let title: String
    var link: String? = nil
    var identifier: String = ""
    /// 允许调用方按页面密度微调分节标题上方留白；默认保持 9pt，不影响练习中心等其他复用页。
    var topPadding: CGFloat = 9
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 0) {
            Text(title).designFont(18, relativeTo: .headline, weight: .bold)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if let link, let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(link)
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                    .designFont(14, relativeTo: .subheadline, weight: .medium)
                    .foregroundStyle(palette.accentText.color)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier(identifier)
            }
        }
        .frame(minHeight: 45)
        .padding(.horizontal, 2)
        .padding(.top, topPadding)
    }
}

/// 课程和更多练习共用一组连续行。只在相邻行之间画分隔线，不在卡片两端重复留白。
struct LearningGroup<Item: Identifiable, Row: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                if item.id != items.first?.id {
                    // 行间 1pt 分隔线使用 Speaker 边框色令牌，明暗外观自动适配。
                    AppHairline()
                }
                row(item)
            }
        }
        .padding(.horizontal, 14)
        .background(palette.card.color, in: RoundedRectangle(cornerRadius: 19))
    }
}

struct LearningRow: View {
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 12) {
            LearningTile(symbol: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).designFont(15.36, relativeTo: .body, weight: .bold)
                if !subtitle.isEmpty {
                    Text(subtitle).designFont(13, relativeTo: .footnote)
                        .foregroundStyle(LearningPalette.secondaryText)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            // 行尾箭头属于辅助引导符号，与副标题共用次要文字色，不抢夺主标题视觉重心。
            Image(systemName: "chevron.right").font(.system(size: 16))
                .foregroundStyle(LearningPalette.secondaryText)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 8)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

/// 页头留在滚动视图外。重新进入页面时回到顶部，加载数据引起的重绘不改变滚动位置。
struct LearningScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 8).id("learning.top")
                    content()
                }
                .padding(.horizontal, 16)
                // 底部留白由 14pt 微增至 20pt，确保滑到底部时最后一张卡片与底部 Tab 栏留出清晰呼吸间距。
                .padding(.bottom, 20)
            }
            .onAppear {
                // 延后到下一个主线程 RunLoop tick 再滚动回顶部，避免在 UINavigationController
                // pop/push 导航栏过渡同一帧内同步驱动 ScrollView 布局而触发布局重入冲突。
                Task { @MainActor in
                    await Task.yield()
                    proxy.scrollTo("learning.top", anchor: .top)
                }
            }
        }
    }
}

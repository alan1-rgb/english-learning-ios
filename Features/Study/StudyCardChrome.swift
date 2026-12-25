import SwiftUI

/// 闪卡与拼写模式共用的卡片外壳（对齐原型 `.flash` 结构）：
/// 1) 顶部固定信息行：左来源标签（今日学习/到期复习）+ 中当前序号 + 右 44×44 收藏按钮；
/// 2) 中间主体区：短内容垂直居中，长释义或大字号下独立纵向滚动，不把卡外评分区挤出屏幕；
/// 3) 底部固定切词行：左 44×44 上一词 + 中提示/翻面插槽 + 右 44×44 下一词。
@MainActor
struct StudyCardShell<CenterControl: View, BodyContent: View>: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let scopeTitle: String
    let positionText: String
    let wordID: String
    let dictionaryService: DictionaryService
    let canGoPrevious: Bool
    let canGoNext: Bool
    let onNavigate: (StudySwipeDirection) -> Void
    @ViewBuilder let centerControl: () -> CenterControl
    @ViewBuilder let content: () -> BodyContent

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(spacing: 0) {
            topBar
            bodyScrollArea
            bottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.card.color, in: shape)
        .overlay {
            // 1pt Speaker 边框在浅色和深色模式下都勾勒出清晰的卡片边界，不依赖原型投影色。
            shape.strokeBorder(palette.border.color, lineWidth: 1)
        }
        .clipShape(shape)
    }

    /// 卡片顶行：左来源、中序号、右收藏书签。
    /// 使用两侧等分容器，保证常规字号下序号严格水平居中，大字号时自动避让不重叠。
    private var topBar: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Text(scopeTitle)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                .foregroundStyle(palette.accentText.color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studyMeasured("study.card.scope")

            Text(positionText)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(palette.accentText.color)
                .lineLimit(1)
                .studyMeasured("study.card.index")

            // 显式绑定 .id(wordID)，确保切换到下一词时重建独立的收藏状态模型，
            // 避免旧词的加载/收藏状态串到新词上。
            StudyCardFavoriteButton(wordID: wordID, service: dictionaryService)
                .id(wordID)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.leading, Tokens.Spacing.md)
        .padding(.trailing, Tokens.Spacing.xs)
        // 右侧收藏按钮自身有 44×44 触控区（18pt 图标周围已有约 13pt 内留白），顶部保留 4pt 即可维持清晰视觉边距，
        // 同时在小屏（375×667）上把更多纵向空间留给卡片中区的释义内容。
        .padding(.top, 4)
    }

    /// 卡片中区：外层用 GeometryReader 读取可用高度，再通过 minHeight 让短内容在 ScrollView 中垂直居中；
    /// 当词条释义较长或开启辅助大字号时，用户可在卡片内部上下滑动阅读。
    private var bodyScrollArea: some View {
        GeometryReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    content()
                }
                .padding(.horizontal, 13)
                // 顶行与底行的 44pt 按钮本身上下已有内留白，这里只需 4pt 轻量保护边距，
                // 避免叠加过多空白把小屏上的常规释义块和「完整释义」按钮顶出可视区域。
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
            }
            // 短内容（如闪卡正面）下按内容尺寸禁用多余的纵向回弹，避免略斜横滑切词时卡片上下抖动；
            // 长释义溢出时仍自动允许正常纵向滚动。兼容 iOS 16.0 最低部署版本。
            .modifier(VerticalScrollBounceBasedOnSize())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 卡片底行：把左右切词按钮移出卡面边缘悬浮层，彻底释放卡片中区的水平宽度。
    /// 按钮本身维持 44×44 触控热区，上下略微收紧外边距以兼顾小屏卡片内容区高度。
    private var bottomBar: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            navigationButton(.previous, symbol: "chevron.left", enabled: canGoPrevious)
            Spacer(minLength: Tokens.Spacing.xxs)
            centerControl()
            Spacer(minLength: Tokens.Spacing.xxs)
            navigationButton(.next, symbol: "chevron.right", enabled: canGoNext)
        }
        .padding(.horizontal, 13)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    /// 底行左右 44×44 切词按钮，保留原有的 study.previous / study.next 测量标识与无障碍文案。
    private func navigationButton(_ direction: StudySwipeDirection, symbol: String, enabled: Bool) -> some View {
        Button {
            onNavigate(direction)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accentText.color)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.25)
        .accessibilityLabel(direction == .previous ? "上一词" : "下一词")
        .accessibilityHint("浏览待学卡，不提交评分")
        .studyMeasured(direction == .previous ? "study.previous" : "study.next")
    }
}

/// 卡片右上角的生词本收藏书签按钮：
/// 直接复用 DictionaryNotebookStateModel，真实同步当前登录账号的生词本收藏状态；
/// 任何网络失败只影响本按钮，绝不阻塞闪卡翻面、拼写判分或 FSRS 评分。
@MainActor
struct StudyCardFavoriteButton: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let wordID: String
    @StateObject private var notebookState: DictionaryNotebookStateModel
    /// 显式保存当前读取生词本状态的异步任务引用：
    /// 相比完全交给 SwiftUI 的 .task 自动延迟取消，在视图 onDisappear 时可以立刻同步 cancel，
    /// 避免卡片刚卸载、网络会话即将关闭时，后台循环还继续发起下一次 /api/v1/me/words 查询。
    @State private var loadTask: Task<Void, Never>?

    init(wordID: String, service: DictionaryService) {
        self.wordID = wordID
        _notebookState = StateObject(wrappedValue: DictionaryNotebookStateModel(wordID: wordID, service: service))
    }

    var body: some View {
        Button {
            Task {
                if notebookState.hasLoaded {
                    await notebookState.toggleFavorite()
                } else {
                    // 初次读取失败时，允许用户点击书签按钮重新拉取真实状态，不盲目覆盖服务端收藏。
                    await notebookState.load()
                }
            }
        } label: {
            ZStack {
                if notebookState.isBusy {
                    ProgressView()
                        .scaleEffect(0.75)
                } else {
                    Image(systemName: notebookState.favorite ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 18, weight: .medium))
                }
            }
            .foregroundStyle(notebookState.errorMessage != nil && !notebookState.hasLoaded
                             ? palette.error.color : palette.accentText.color)
            .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(notebookState.isBusy || (!notebookState.hasLoaded && notebookState.errorMessage == nil))
        .accessibilityLabel(notebookState.favorite ? "取消收藏" : "收藏单词")
        .accessibilityHint("切换这个单词在生词本中的收藏状态")
        .accessibilityValue(accessibilityStateText)
        .studyMeasured("study.favorite")
        .onAppear {
            startLoadingFavoriteState()
        }
        .onChange(of: wordID) { _ in
            startLoadingFavoriteState()
        }
        .onDisappear {
            // 视图离屏时立刻取消尚未结束的查询任务，防止残留请求在页面销毁后继续运行。
            loadTask?.cancel()
            loadTask = nil
        }
    }

    /// 重启一次收藏状态查询：如果之前有未完成的查询任务，先取消它，再发起新的读取。
    private func startLoadingFavoriteState() {
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            await notebookState.load()
        }
    }

    private var accessibilityStateText: String {
        if notebookState.isBusy { return "更新中" }
        if notebookState.hasLoaded { return notebookState.favorite ? "已收藏" : "未收藏" }
        return notebookState.errorMessage == nil ? "状态未读取" : "读取失败，点按重试"
    }
}

/// 在 iOS 16.4+ 上按内容高度自动决定纵向回弹，保持对 iOS 16.0 最低版本的编译与运行兼容。
private struct VerticalScrollBounceBasedOnSize: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.4, *) {
            content.scrollBounceBehavior(.basedOnSize)
        } else {
            content
        }
    }
}

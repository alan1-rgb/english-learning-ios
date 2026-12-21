import SwiftUI

/// 闪卡与拼写模式共用的卡片外壳（对齐原型 `.flash` 结构）：
/// 1) 顶部固定信息行：左来源标签（今日学习/到期复习）+ 中当前序号 + 右 44×44 收藏按钮；
/// 2) 中间主体区：短内容垂直居中，长释义或大字号下独立纵向滚动，不把卡外评分区挤出屏幕；
/// 3) 底部固定切词行：左 44×44 上一词 + 中提示/翻面插槽 + 右 44×44 下一词。
@MainActor
struct StudyCardShell<CenterControl: View, BodyContent: View>: View {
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
        .background(Tokens.Colors.card, in: shape)
        .overlay {
            // 1pt Speaker 边框在浅色和深色模式下都勾勒出清晰的卡片边界，不依赖原型投影色。
            shape.strokeBorder(Tokens.Colors.border, lineWidth: 1)
        }
        .clipShape(shape)
    }

    /// 卡片顶行：左来源、中序号、右收藏书签。
    /// 使用两侧等分容器，保证常规字号下序号严格水平居中，大字号时自动避让不重叠。
    private var topBar: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Text(scopeTitle)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                .foregroundStyle(Tokens.Colors.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .studyMeasured("study.card.scope")

            Text(positionText)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(Tokens.Colors.primary)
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
        .padding(.top, 7)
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
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 卡片底行：对齐原型 `padding: 4px 13px 9px`，把左右切词按钮移出卡面边缘悬浮层，
    /// 彻底释放卡片中区的水平宽度。
    private var bottomBar: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            navigationButton(.previous, symbol: "chevron.left", enabled: canGoPrevious)
            Spacer(minLength: Tokens.Spacing.xxs)
            centerControl()
            Spacer(minLength: Tokens.Spacing.xxs)
            navigationButton(.next, symbol: "chevron.right", enabled: canGoNext)
        }
        .padding(.horizontal, 13)
        .padding(.top, 4)
        .padding(.bottom, 9)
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
        .foregroundStyle(Tokens.Colors.primary)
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
    let wordID: String
    @StateObject private var notebookState: DictionaryNotebookStateModel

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
                             ? Tokens.Colors.error : Tokens.Colors.primary)
            .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(notebookState.isBusy || (!notebookState.hasLoaded && notebookState.errorMessage == nil))
        .accessibilityLabel(notebookState.favorite ? "取消收藏" : "收藏单词")
        .accessibilityHint("切换这个单词在生词本中的收藏状态")
        .accessibilityValue(accessibilityStateText)
        .studyMeasured("study.favorite")
        .task(id: wordID) {
            await notebookState.load()
        }
    }

    private var accessibilityStateText: String {
        if notebookState.isBusy { return "更新中" }
        if notebookState.hasLoaded { return notebookState.favorite ? "已收藏" : "未收藏" }
        return notebookState.errorMessage == nil ? "状态未读取" : "读取失败，点按重试"
    }
}

import SwiftUI

/// 语法练习目录页：按分类以原型同款的“卡外分类标题 + 单张分组圆角灰卡”列出语法点与个人首答/重试汇总。
/// 本页沿用 Study / Hub 已有的 NavigationStack，只调整视觉结构与对比度，不改动数据加载或统计逻辑。
@MainActor
struct GrammarView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @StateObject private var model: GrammarListModel

    init(service: GrammarService) {
        _model = StateObject(wrappedValue: GrammarListModel(service: service))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                // 顶部紧凑说明：保留“首答与重试互不覆盖”的业务提示，并用 textTertiary 保证浅深色可读性。
                Text("选择语法点查看讲解并做专项练习。汇总含各版本首答与重试，重试不改写首答成绩。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)

                if let message = model.errorMessage { errorNotice(message) }
                if let message = model.summaryError { errorNotice(message) }
                if model.isLoading {
                    AppStateView.loading(
                        message: "正在读取语法点与个人汇总…",
                        compact: !model.points.isEmpty
                    )
                }
                if model.hasLoaded && model.points.isEmpty {
                    AppStateView.empty(
                        symbol: "text.book.closed",
                        title: "暂无语法点",
                        message: "当前还没有可练习的语法点，请稍后下拉刷新。"
                    )
                    .accessibilityIdentifier("grammar.empty")
                }

                // 每个语法分类由“卡外小标题 + 单张圆角灰卡容器”组成，容器内多行之间画 1pt 细分隔线。
                ForEach(model.categories) { category in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text(category.name)
                            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                            .foregroundStyle(palette.textPrimary.color)
                            .padding(.horizontal, Tokens.Spacing.xxs)

                        VStack(spacing: 0) {
                            ForEach(Array(category.points.enumerated()), id: \.element.id) { index, row in
                                // 传入 showsCardContainer: false，使每条语法点作为分组卡片内的一行渲染。
                                GrammarPointLink(
                                    point: row.point,
                                    service: model.service,
                                    onAttemptSaved: { await model.refresh() },
                                    showsCardContainer: false
                                ) {
                                    Text("首答：\(row.firstRateText) · 重试：\(row.retryRateText)")
                                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                                        .foregroundStyle(palette.textSecondary.color)
                                }

                                // 除最后一行外，在行底绘制左侧缩进 16pt 的 1pt 细分隔线，贴合 iOS 分组列表习惯。
                                if index < category.points.count - 1 {
                                    Rectangle()
                                        .fill(palette.border.color)
                                        .frame(height: 1)
                                        .padding(.leading, Tokens.Spacing.md)
                                }
                            }
                        }
                        .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                    }
                }
            }
            // 对齐原型：左右 16pt、顶部 8pt、底部 16pt。
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.md)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        // 对齐原型导航标题“语法练习”。
        .navigationTitle("语法练习")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
    }

    /// 加载或汇总报错卡片：无列表数据时使用标准 230pt 错误卡，已有列表数据时使用紧凑态避免挤占列表。
    private func errorNotice(_ message: String) -> some View {
        AppStateView.error(
            title: "语法练习加载失败",
            message: message,
            actionTitle: "重试加载",
            isRetrying: model.isLoading,
            compact: !model.points.isEmpty
        ) {
            Task { await model.refresh() }
        }
        .accessibilityIdentifier("grammar.list.error")
    }
}

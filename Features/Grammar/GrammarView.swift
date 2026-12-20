import SwiftUI

/// 语法练习目录页：按分类以原型同款的“卡外分类标题 + 单张分组圆角灰卡”列出语法点与个人首答/重试汇总。
/// 本页沿用 Study / Hub 已有的 NavigationStack，只调整视觉结构与对比度，不改动数据加载或统计逻辑。
@MainActor
struct GrammarView: View {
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
                    .foregroundStyle(Tokens.Colors.textTertiary)

                if let message = model.errorMessage { errorNotice(message) }
                if let message = model.summaryError { errorNotice(message) }
                if model.isLoading {
                    ProgressView("正在读取语法点与个人汇总…")
                        .progressViewStyle(AppProgressViewStyle())
                }
                if model.hasLoaded && model.points.isEmpty {
                    Label("暂无语法点", systemImage: "text.book.closed")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, Tokens.Spacing.xl)
                        .speakerCard()
                        .accessibilityIdentifier("grammar.empty")
                }

                // 每个语法分类由“卡外小标题 + 单张圆角灰卡容器”组成，容器内多行之间画 1pt 细分隔线。
                ForEach(model.categories) { category in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text(category.name)
                            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                            .foregroundStyle(Tokens.Colors.textPrimary)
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
                                        .foregroundStyle(Tokens.Colors.textTertiary)
                                }

                                // 除最后一行外，在行底绘制左侧缩进 16pt 的 1pt 细分隔线，贴合 iOS 分组列表习惯。
                                if index < category.points.count - 1 {
                                    Rectangle()
                                        .fill(Tokens.Colors.border)
                                        .frame(height: 1)
                                        .padding(.leading, Tokens.Spacing.md)
                                }
                            }
                        }
                        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                    }
                }
            }
            // 对齐原型：左右 16pt、顶部 8pt、底部 16pt。
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.md)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        // 对齐原型导航标题“语法练习”。
        .navigationTitle("语法练习")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
    }

    /// 加载或汇总报错卡片：文字用错误色提示，重试按钮复用 Speaker 次按钮。
    private func errorNotice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(message)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(Tokens.Colors.error)
            Button {
                Task { await model.refresh() }
            } label: {
                Text("重试加载").frame(maxWidth: .infinity)
            }
            .buttonStyle(.appSecondary)
            .disabled(model.isLoading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("grammar.list.error")
    }
}

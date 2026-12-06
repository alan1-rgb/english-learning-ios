import SwiftUI

/// 语法入口使用 Study 已有的 NavigationStack，列表与详情都只是在同一导航栈中推进。
@MainActor
struct GrammarView: View {
    @StateObject private var model: GrammarListModel

    init(service: GrammarService) {
        _model = StateObject(wrappedValue: GrammarListModel(service: service))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                Text("按语法点学习，再通过练习检验理解。")
                Text("个人汇总包含所有版本的首答和重试；重试不会改写首答成绩。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                if let message = model.errorMessage { errorNotice(message) }
                if let message = model.summaryError { errorNotice(message) }
                if model.isLoading { ProgressView("正在读取语法点与个人汇总…") }
                if model.hasLoaded && model.points.isEmpty {
                    Label("暂无语法点", systemImage: "text.book.closed")
                        .accessibilityIdentifier("grammar.empty")
                }
                ForEach(model.categories) { category in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                        Text(category.name)
                            .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                        ForEach(category.points) { row in
                            NavigationLink {
                                GrammarDetailView(pointId: row.id, service: model.service) {
                                    // 成绩由服务端汇总；收到成功回执就刷新，返回列表时可看到最新结果。
                                    await model.refresh()
                                }
                            } label: {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                                        Text(row.point.title).fontWeight(.semibold)
                                        Text("首答：\(row.firstRateText)")
                                        Text("重试：\(row.retryRateText)")
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "chevron.right").accessibilityHidden(true)
                                }
                                .padding(Tokens.Spacing.lg)
                                .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("grammar.point.\(row.id)")
                        }
                    }
                }
            }
            .padding(Tokens.Spacing.xl)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("语法")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.refresh() }
    }

    private func errorNotice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(message)
            Button("重试加载") { Task { await model.refresh() } }
                .disabled(model.isLoading)
        }
        .accessibilityIdentifier("grammar.list.error")
    }
}

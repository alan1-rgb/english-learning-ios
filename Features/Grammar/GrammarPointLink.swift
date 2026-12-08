import SwiftUI

/// 语法目录和课文关联列表共用同一种卡片与导航，避免两个入口的详情行为逐渐不同。
/// 调用方只补充类别或成绩；标题、箭头、Speaker 表面及详情目标集中维护。
@MainActor
struct GrammarPointLink<Content: View>: View {
    let point: GrammarPointSummary
    let service: GrammarService
    var onAttemptSaved: () async -> Void = {}
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationLink {
            GrammarDetailView(pointId: point.id, service: service, onAttemptSaved: onAttemptSaved)
        } label: {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    Text(point.title).fontWeight(.semibold)
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .speakerCard()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("grammar.point.\(point.id)")
    }
}

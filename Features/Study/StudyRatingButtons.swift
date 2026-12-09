import SwiftUI

/// 正式学习与自由练习共用四档按钮。组件只显示提示并发送点击事件，不决定是否保存评分。
/// 间隔由调用方提供：正式学习取后端 preview，笔记本取本轮队列，二者不会混用。
struct StudyRatingButtons: View {
    let canRate: Bool
    let intervalText: (StudyRating) -> String
    let identifierPrefix: String
    // 只让正式学习选择单行中文布局；生词本自由练习继续使用原来的两列展示。
    var compact = false
    let rate: (StudyRating) -> Void

    var body: some View {
        // 四列时每档占相同宽度，评分区高度稳定；小字号间隔仍使用服务端预览值。
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: compact ? Tokens.Spacing.xxs : nil),
                                 count: compact ? 4 : 2), spacing: Tokens.Spacing.sm) {
            ForEach(StudyRating.allCases) { rating in
                Button {
                    rate(rating)
                } label: {
                    VStack(spacing: Tokens.Spacing.xxs) {
                        if compact {
                            Text(rating.compactTitle).fontWeight(.semibold)
                        } else {
                            Text(rating.rawValue).fontWeight(.semibold)
                            Text(rating.title)
                        }
                        Text(intervalText(rating))
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    }
                    .lineLimit(compact ? 1 : nil)
                    .minimumScaleFactor(compact ? 0.7 : 1)
                    .padding(compact ? Tokens.Spacing.xxs : Tokens.Spacing.sm)
                    // 主学习页不再有独立切词行，将释放的空间用于 64pt 高评分钮，方便拇指点按。
                    .frame(maxWidth: .infinity, minHeight: compact ? 64 : Tokens.TabBar.minimumTouchSize)
                    .foregroundStyle(Tokens.Colors.onPrimary)
                    .background(Tokens.Colors.primary,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .buttonStyle(.plain)
                .disabled(!canRate)
                .opacity(canRate ? 1 : 0.5)
                .studyMeasured("\(identifierPrefix).rating.\(rating.rawValue)")
            }
        }
    }
}

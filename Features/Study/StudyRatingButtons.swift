import SwiftUI

/// 正式学习与自由练习共用四档按钮。组件只显示提示并发送点击事件，不决定是否保存评分。
/// 间隔由调用方提供：正式学习取后端 preview，笔记本取本轮队列，二者不会混用。
struct StudyRatingButtons: View {
    let canRate: Bool
    let intervalText: (StudyRating) -> String
    let identifierPrefix: String
    let rate: (StudyRating) -> Void

    var body: some View {
        // 两列为小屏幕和大字体保留触摸空间，四个英文评级与间隔始终完整显示。
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Tokens.Spacing.sm) {
            ForEach(StudyRating.allCases) { rating in
                Button {
                    rate(rating)
                } label: {
                    VStack(spacing: Tokens.Spacing.xxs) {
                        Text(rating.rawValue).fontWeight(.semibold)
                        Text(rating.title)
                        Text(intervalText(rating))
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    }
                    .padding(Tokens.Spacing.sm)
                    .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                    .foregroundStyle(Tokens.Colors.onPrimary)
                    .background(Tokens.Colors.primary,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .buttonStyle(.plain)
                .disabled(!canRate)
                .opacity(canRate ? 1 : 0.5)
                .accessibilityIdentifier("\(identifierPrefix).rating.\(rating.rawValue)")
            }
        }
    }
}

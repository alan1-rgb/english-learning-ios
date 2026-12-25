import SwiftUI

/// 正式学习与自由练习共用评分按钮区。组件只负责展示按钮与回传点击，不直接发起网络请求。
/// 间隔由调用方提供：正式学习取后端 FSRS preview，生词本自由练习取本轮队列，二者互不混用。
struct StudyRatingButtons: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let canRate: Bool
    let intervalText: (StudyRating) -> String
    let identifierPrefix: String
    /// true 表示主学习页的紧凑原型样式（支持 4 档闪卡与 3 档拼写自评）；
    /// false 保留生词本自由练习原有的两列双行样式，互不影响。
    var compact = false
    /// 允许调用方传入要展示的评分档位：闪卡默认全部 4 档，拼写首答正确时传入 [Hard, Good, Easy]。
    var ratings: [StudyRating] = StudyRating.allCases
    let rate: (StudyRating) -> Void
    /// 读取系统动态字号：在辅助大字号下自动从单行 4 列切换为 2×2 网格，避免文字挤扁或截断。
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 对齐原型 `.large .rating` 规则：辅助大字号（accessibility1 及以上）启用 2 列横向排布。
    private var usesLargeCompactGrid: Bool {
        compact && dynamicTypeSize >= .accessibility1
    }

    /// 计算网格列数：自由练习固定 2 列；正式学习大字号 2 列，常规字号按档位数铺满单行（4 列或 3 列）。
    private var columnCount: Int {
        if !compact { return 2 }
        if usesLargeCompactGrid { return min(2, max(1, ratings.count)) }
        return max(1, ratings.count)
    }

    var body: some View {
        // 原型规定主学习页评分区按钮间距为 7pt；自由练习维持原有间距。
        let itemSpacing: CGFloat = compact ? 7 : Tokens.Spacing.sm
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: itemSpacing), count: columnCount),
            spacing: itemSpacing
        ) {
            ForEach(ratings) { rating in
                Button {
                    rate(rating)
                } label: {
                    buttonLabel(for: rating)
                }
                .buttonStyle(.plain)
                .disabled(!canRate)
                .opacity(canRate ? 1 : 0.5)
                .studyMeasured("\(identifierPrefix).rating.\(rating.rawValue)")
            }
        }
    }

    /// 按模式与字号渲染单个评分按钮：
    /// - 正式学习常规字号：圆角 15pt、最小高 67pt，纵向排布主标与间隔；
    /// - 正式学习大字号：圆角 15pt、最小高 48pt，横向排布主标与间隔，减少单按钮高度；
    /// - 生词本自由练习：维持原有蓝底白字与双行标题。
    @ViewBuilder
    private func buttonLabel(for rating: StudyRating) -> some View {
        if compact {
            let palette = compactPalette(for: rating)
            let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
            Group {
                if usesLargeCompactGrid {
                    HStack(spacing: 6) {
                        Text(rating.compactTitle)
                            .designFont(Tokens.Typography.labelMedium.size, relativeTo: .body, weight: .bold)
                        Text(intervalText(rating))
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .medium)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, Tokens.Spacing.xs)
                    .frame(maxWidth: .infinity, minHeight: 48)
                } else {
                    VStack(spacing: 3) {
                        Text(rating.compactTitle)
                            .designFont(Tokens.Typography.labelMedium.size, relativeTo: .body, weight: .bold)
                        Text(intervalText(rating))
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .medium)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, Tokens.Spacing.xxs)
                    .padding(.vertical, Tokens.Spacing.xs)
                    .frame(maxWidth: .infinity, minHeight: 67)
                }
            }
            .foregroundStyle(palette.foreground)
            .background(palette.background, in: shape)
            .overlay {
                if let border = palette.border {
                    shape.strokeBorder(border, lineWidth: 1)
                }
            }
            .contentShape(shape)
        } else {
            VStack(spacing: Tokens.Spacing.xxs) {
                Text(rating.rawValue).fontWeight(.semibold)
                Text(rating.title)
                Text(intervalText(rating))
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
            }
            .padding(Tokens.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
            .foregroundStyle(palette.onPrimary.color)
            .background(palette.primaryFill.color,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
        }
    }

    /// 正式学习四档按钮的 Speaker 配色方案：
    /// 全部色值均来自 Tokens.Colors（不抄原型色），并在明暗模式下自动适配。
    private func compactPalette(for rating: StudyRating) -> (background: Color, foreground: Color, border: Color?) {
        switch rating {
        case .again:
            // 重来：使用 Speaker 错误语义色的浅底 + 实色文字，强调需要很快再复习。
            return (palette.error.color.opacity(0.12), palette.error.color, nil)
        case .hard:
            // 困难：Speaker 色板无橙色，使用卡片灰底 + 主文字 + 1pt 边框保持克制区分。
            return (palette.card.color, palette.textPrimary.color, palette.border.color)
        case .good:
            // 良好：默认主推档位，使用 Speaker 主蓝实心底 + 白字。
            return (palette.accentText.color, palette.onPrimary.color, nil)
        case .easy:
            // 简单：使用 Speaker 成功语义色的浅底 + 实色文字，传达轻松掌握。
            return (palette.success.color.opacity(0.12), palette.success.color, nil)
        }
    }
}

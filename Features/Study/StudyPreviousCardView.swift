import SwiftUI

/// 上一词以只读详情展示，不回退队列索引，避免回看时意外重复提交或改变当前卡的首次成绩。
struct StudyPreviousCardView: View {
    let card: StudyCompletedCard
    // 回看沿用调用页的沉浸状态；不创建答案文字，辅助功能也不能绕过隐藏。
    var hidesAnswer = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                    Text("已保存 · \(card.result.rating.rawValue)")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                    Text(card.word.word)
                        .designFont(Tokens.Typography.titleSize, relativeTo: .largeTitle, weight: .bold)
                    if hidesAnswer {
                        Text("沉浸自测中，释义已隐藏")
                    } else {
                        Text(StudyText.readable(card.word.translation) ?? StudyText.readable(card.word.definition) ?? "暂无释义")
                    }
                    if let correct = card.result.firstCorrect {
                        Label(correct ? "首次拼写正确" : "首次拼写错误，已按 Again 保存",
                              systemImage: correct ? "checkmark.circle.fill" : "xmark.circle.fill")
                            // 对错反馈只沿用现有组件与 Speaker 语义色，没有额外的 Figma 形态来源。
                            .foregroundStyle(correct ? Tokens.Colors.success : Tokens.Colors.error)
                    }
                    Text("下次复习：\(card.intervalText)")
                    Text("此处仅回看已保存结果，不会再次计分。")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                .padding(Tokens.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .background(Tokens.Colors.background)
            .navigationTitle("上一词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

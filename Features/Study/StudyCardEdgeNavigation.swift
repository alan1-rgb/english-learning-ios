import SwiftUI

/// 闪卡和拼写共用边缘切词按钮，不占用卡片下方的独立一行。
/// 中间的 Spacer 不绘制背景，因此不会挡住单词听音、翻面或拼写输入。
struct StudyCardEdgeNavigation: View {
    let canGoPrevious: Bool
    let canGoNext: Bool
    let navigate: (StudySwipeDirection) -> Void

    var body: some View {
        HStack(spacing: 0) {
            edgeButton(.previous, symbol: "‹", enabled: canGoPrevious)
            Spacer(minLength: 0)
            edgeButton(.next, symbol: "›", enabled: canGoNext)
        }
    }

    private func edgeButton(_ direction: StudySwipeDirection, symbol: String, enabled: Bool) -> some View {
        Button { navigate(direction) } label: {
            Text(symbol).font(.system(size: 32, weight: .light))
                .frame(width: 44, height: 64)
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

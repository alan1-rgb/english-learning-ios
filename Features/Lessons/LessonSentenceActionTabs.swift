import SwiftUI

/// 单句面板按声明顺序显示四项，听写和录音都要等用户明确操作。
enum LessonSentenceActionTab: String, CaseIterable, Identifiable {
    case examples, dictation, speaking, explanation

    var id: String { rawValue }
    var title: String {
        switch self {
        case .examples: return "例句"
        case .dictation: return "听写"
        case .speaking: return "跟读"
        case .explanation: return "详解"
        }
    }
}

/// 只保存页面的展开位置和选中项，不进入数据层，也不改变句子原始索引。
/// 切句、切 Tab 和收起统一先关闭旧内容，避免离开跟读后录音仍在后台运行。
struct LessonSentenceActionState {
    private(set) var expandedIndex: Int?
    private(set) var selectedTab: LessonSentenceActionTab = .examples

    mutating func toggleSentence(_ index: Int, closeContent: () -> Void) {
        let nextIndex = expandedIndex == index ? nil : index
        close(closeContent: closeContent)
        expandedIndex = nextIndex
    }

    mutating func select(_ tab: LessonSentenceActionTab, closeContent: () -> Void) {
        // 重复点击当前 Tab 不关闭结果或录音；面板收起时也不接受无目标的选择。
        guard expandedIndex != nil, selectedTab != tab else { return }
        closeContent()
        selectedTab = tab
    }

    mutating func close(closeContent: () -> Void) {
        closeContent()
        expandedIndex = nil
        selectedTab = .examples
    }
}

/// 每个按钮占一列，整块都能点。选中项随原有状态刷新，不另外保存一份选择。
struct LessonSentenceActionTabs: View {
    let selectedTab: LessonSentenceActionTab
    let sentenceIndex: Int
    let select: (LessonSentenceActionTab) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LessonSentenceActionTab.allCases) { tab in
                Button { select(tab) } label: {
                    Text(tab.title)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 44)
                        .background(selectedTab == tab ? Tokens.Colors.surfaceBlue : .clear,
                                    in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                .accessibilityIdentifier("lesson.actions.\(sentenceIndex).tab.\(tab.rawValue)")
            }
        }
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
        .padding(.vertical, 14)
    }
}

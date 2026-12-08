import SwiftUI

/// Tab 只决定当前显示哪一块现有内容；选中 Tab 本身不会发起 AI 请求、开始录音或跳转听写。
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

/// 横向滚动保持四个 Tab 同排；辅助大字体不会把它们挤成竖排操作列表。
struct LessonSentenceActionTabs: View {
    let selectedTab: LessonSentenceActionTab
    let sentenceIndex: Int
    let select: (LessonSentenceActionTab) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Tokens.Spacing.xs) {
                ForEach(LessonSentenceActionTab.allCases) { tab in
                    Button { select(tab) } label: {
                        LessonChipLabel(title: tab.title, isSelected: selectedTab == tab)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第 \(sentenceIndex + 1) 句\(tab.title)")
                    .accessibilityValue(selectedTab == tab ? "已选中" : "未选中")
                    .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                    .accessibilityIdentifier("lesson.actions.\(sentenceIndex).tab.\(tab.rawValue)")
                }
            }
        }
    }
}

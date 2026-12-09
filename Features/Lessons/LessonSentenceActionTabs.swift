import SwiftUI

/// 例句、详解和跟读 Tab 直接打开各自的 sheet；听写仍保留确认入口，录音仍需明确点按。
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
@MainActor
struct LessonSentenceActionTabs: View {
    // 直接观察能力查询结果，页面首次加载完成后例句 Tab 才能即时由禁用变为可用。
    @ObservedObject var examples: ExamplesModel
    let examplesTarget: ExamplesTarget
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
                    // 沿用原例句入口的能力与来源校验，禁止无效来源发出生成请求。
                    .disabled(tab == .examples && (!examples.canOpen || examplesTarget.validationMessage != nil))
                    .accessibilityLabel("第 \(sentenceIndex + 1) 句\(tab.title)")
                    .accessibilityValue(selectedTab == tab ? "已选中" : "未选中")
                    .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                    .accessibilityIdentifier("lesson.actions.\(sentenceIndex).tab.\(tab.rawValue)")
                }
            }
        }
    }
}

import Foundation

/// 语法选择题选项的四种视觉状态。
/// 把“选项该画成浅蓝、主色还是带对/错标记”独立建模，方便视图与单元测试共用同一套规则。
enum GrammarChoiceOptionState: Equatable {
    /// 未选中：使用浅蓝底（surfaceBlue）+ 主色字（primary）。
    case unselected
    /// 已选中但尚未拿到对应选项的判分结果（或答完后改选了其他项）：使用主色底（primary）+ 白字（onPrimary）。
    case selected
    /// 已选中且最近一次提交的正是该选项并且服务端判为正确：主色底 + 白字 + 成功勾选标记。
    case submittedCorrect
    /// 已选中且最近一次提交的正是该选项并且服务端判为错误：主色底 + 白字 + 错误叉号标记。
    case submittedWrong

    /// 只要处于选中态（无论是否已出判分结果），背景都高亮为主色并视为无障碍选中项。
    var isHighlighted: Bool {
        self != .unselected
    }
}

/// 语法详情页“单题聚焦卡片”的翻页与状态计算辅助工具。
/// 保持纯函数设计，不持有任何网络或 SwiftUI 状态，确保不会修改既有提交业务，并能被 XCTest 完整覆盖。
enum GrammarExercisePager {
    /// 计算当前应该展示的题目下标。
    /// 规则优先级：
    /// 1. 题目数组为空时安全返回 0；
    /// 2. 如果当前存在待确认提交（pendingExerciseId != nil），强制锁定到该题，避免用户切题后丢失“确认上次提交”的上下文；
    /// 3. 否则把当前下标安全钳制到有效范围 [0, exercises.count - 1]，防止刷新后题数减少导致数组越界崩溃。
    static func resolvedIndex(
        current: Int,
        exercises: [GrammarExercise],
        pendingExerciseId: String?
    ) -> Int {
        guard !exercises.isEmpty else { return 0 }
        if let pendingId = pendingExerciseId,
           let pendingIndex = exercises.firstIndex(where: { $0.id == pendingId }) {
            return pendingIndex
        }
        return min(max(current, 0), exercises.count - 1)
    }

    /// 判断当前是否允许切换题目。
    /// 只有题目总数超过 1 道，且没有正在提交或待确认的作答时，才允许切题。
    static func canSwitch(total: Int, pendingExerciseId: String?, submittingId: String?) -> Bool {
        total > 1 && pendingExerciseId == nil && submittingId == nil
    }

    /// 计算“下一题”的目标下标：对齐原型 nextQuiz 交互，末题之后循环回到第 1 题（下标 0）。
    static func nextIndex(after current: Int, total: Int) -> Int {
        guard total > 0 else { return 0 }
        let clamped = min(max(current, 0), total - 1)
        return (clamped + 1) % total
    }

    /// 计算“上一题”的目标下标：第 1 题之前循环跳到末题。
    static func previousIndex(before current: Int, total: Int) -> Int {
        guard total > 0 else { return 0 }
        let clamped = min(max(current, 0), total - 1)
        return (clamped - 1 + total) % total
    }

    /// 计算单道选择题（CHOICE）中某个选项的视觉状态。
    /// - Parameters:
    ///   - option: 当前正在渲染的选项文案。
    ///   - currentAnswer: 用户目前在草稿里选中的选项文案。
    ///   - latestResult: 服务端返回的本题最近一次提交结果（未提交时为 nil）。
    /// - Returns: 对应的选项视觉状态。
    static func choiceState(
        option: String,
        currentAnswer: String,
        latestResult: GrammarAttempt?
    ) -> GrammarChoiceOptionState {
        guard currentAnswer == option else { return .unselected }
        if let result = latestResult, result.answer == option {
            return result.correct ? .submittedCorrect : .submittedWrong
        }
        return .selected
    }
}

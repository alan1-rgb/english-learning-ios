import Foundation

/// 逐句听写页面的纯展示逻辑辅助工具。
/// 把“能不能切上一句/下一句”“什么时候才能显示译文”“进度条文案怎么拼”从 SwiftUI 视图里抽出来，
/// 好处是：既能让视图代码更清晰，也能在 XCTest 单元测试里直接验证边界条件，防止误改导致提前泄题或越界。
enum DictationPresentation {
    /// 判断“上一句”按钮是否可点击。
    /// - Parameters:
    ///   - index: 当前所在句子的下标（从 0 开始，0 表示第 1 句）。
    ///   - canSelect: 模型当前是否允许切句（提交中或有待确认提交时为 false，避免切走导致状态错乱）。
    /// - Returns: 只有模型允许切句且当前不是第 1 句（index > 0）时才返回 true，不会越界循环。
    static func canSelectPrevious(index: Int, canSelect: Bool) -> Bool {
        canSelect && index > 0
    }

    /// 判断“下一句”按钮是否可点击。
    /// - Parameters:
    ///   - index: 当前所在句子的下标（从 0 开始）。
    ///   - sentenceCount: 本课可听写的总句数（已按接口约束最多截断为 200 句）。
    ///   - canSelect: 模型当前是否允许切句。
    /// - Returns: 只有模型允许切句、总句数大于 0 且当前不是最后一句时才返回 true。
    static func canSelectNext(index: Int, sentenceCount: Int, canSelect: Bool) -> Bool {
        canSelect && sentenceCount > 0 && index >= 0 && index + 1 < sentenceCount
    }

    /// 计算核对结果区要显示的当前句中文译文。
    /// 防泄题红线：在用户点击“核对答案”并拿到服务端判分结果（result != nil）之前，
    /// 无论句子本身有没有译文，这里都必须返回 nil，绝不提前暴露句子含义。
    /// - Parameters:
    ///   - sentence: 当前正在听写的句子数据。
    ///   - result: 服务端返回的本次判分结果；未提交时为 nil。
    /// - Returns: 已提交且译文去掉首尾空白后非空时返回译文字符串，否则返回 nil。
    static func revealedTranslation(sentence: LessonSentence?, result: DictationAttempt?) -> String? {
        guard result != nil, let sentence = sentence else { return nil }
        let trimmed = sentence.translation.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 组装进度条下方的紧凑说明文案。
    /// 本轮进度只统计实际提交成功的去重句数，跳句不增加完成数。
    /// - Parameters:
    ///   - completed: 本轮已提交成功的去重句数。
    ///   - total: 本课可听写的总句数。
    /// - Returns: 全部完成时返回“本轮已完成 · N / N 句”，否则返回“本轮已提交 X / N 句”。
    static func progressText(completed: Int, total: Int) -> String {
        let safeTotal = max(0, total)
        let safeCompleted = min(max(0, completed), safeTotal)
        if safeTotal > 0, safeCompleted == safeTotal {
            return "本轮已完成 · \(safeTotal) / \(safeTotal) 句"
        }
        return "本轮已提交 \(safeCompleted) / \(safeTotal) 句"
    }
}

import Foundation

/// 词汇配对卡片的四种视觉状态。
/// 把状态判定集中为枚举，保证单卡背景、边框、文字颜色、透明度和无障碍属性来自同一真相来源。
enum MatchingCardVisualState: Equatable {
    /// 默认未选中态：灰底 + 细边框 + 主文字色。
    case normal
    /// 当前正在选中态：Speaker 主色实心底（#007AFF）+ 白色粗体字。
    case selected
    /// 已配对完成态：灰底 + 绿勾前缀 + 降低透明度并禁用点击。
    case matched
    /// 短暂错配提示态（800ms）：Speaker 错误色（#D53F36）描边与轻错误底，但不锁卡。
    case mistaken
}

/// 等高 2 列配对网格中的一行数据，左列为英文单词，右列为中文释义。
/// 严格按索引配对 game.words[index] 与 game.meanings[index]，完整保留原有的独立洗牌顺序。
struct MatchingGridRow: Identifiable, Equatable {
    let index: Int
    let word: MatchingItem
    let meaning: MatchingItem

    var id: Int { index }
}

/// 配对网格下方的状态提示语义模型，对应原型底部居中提示语的三种状态。
enum MatchingStatusHint: Equatable {
    /// 进行中默认引导。
    case playing(String)
    /// 800ms 错配提示。
    case mismatch(String)
    /// 全部配对完成。
    case complete(String)
}

/// 词汇配对页面的纯展示逻辑辅助工具。
/// 不持有任何网络或状态机数据，专门负责卡片状态优先级、逐行成对组装与提示文案，方便 XCTest 直接测试。
enum MatchingCardPresentation {
    /// 计算某张卡片当前的视觉状态。
    /// 优先级严格按：已配对（matched） > 错配提示（mistaken） > 选中态（selected） > 默认态（normal）。
    /// - Parameters:
    ///   - itemID: 卡片对应的词汇 ID。
    ///   - isWord: true 表示左列单词卡，false 表示右列释义卡。
    ///   - game: 当前单局配对状态机快照。
    static func state(itemID: String, isWord: Bool, game: MatchingGame) -> MatchingCardVisualState {
        if game.matchedIDs.contains(itemID) {
            return .matched
        }
        let mistakenID = isWord ? game.mismatch?.wordID : game.mismatch?.meaningID
        if mistakenID == itemID {
            return .mistaken
        }
        let selectedID = isWord ? game.selectedWordID : game.selectedMeaningID
        if selectedID == itemID {
            return .selected
        }
        return .normal
    }

    /// 把左右两列洗牌后的列表逐行配成 2 列网格行数据。
    /// 取两列长度的较小值防止异常情况下越界，且绝不重新排序或改写原洗牌结果。
    static func rows(for game: MatchingGame) -> [MatchingGridRow] {
        let count = min(game.words.count, game.meanings.count)
        guard count > 0 else { return [] }
        return (0..<count).map { index in
            MatchingGridRow(index: index, word: game.words[index], meaning: game.meanings[index])
        }
    }

    /// 根据当前对局进度生成网格下方的状态提示。
    static func statusHint(for game: MatchingGame) -> MatchingStatusHint {
        if game.isComplete {
            return .complete("全部匹配成功！")
        }
        if game.mismatch != nil {
            return .mismatch("这两个不匹配，请再试一次")
        }
        return .playing("点击英文单词和对应的中文释义")
    }
}

import Foundation

/// 接口直接返回已经筛选好释义的题目，不再查询词典，也不在客户端重新选择 translation。
/// 数据库 ID 用字符串保存，避免大整数在不同平台之间丢失精度。
struct MatchingItem: Decodable, Identifiable, Equatable {
    let id: String
    let word: String
    let meaning: String
}

struct MatchingRound: Decodable, Equatable {
    let items: [MatchingItem]
    let requestedCount: Int
    // 这是本次抽词后可用的数量，不是词书总词数；少于 8 时后端会把 items 置空。
    let availableCount: Int
}

/// 单局状态机不依赖网络、SwiftUI 或计时器。所有时间由调用方传入，测试无需真的等几秒。
struct MatchingGame: Equatable {
    struct Mismatch: Equatable, Identifiable {
        // 每次错误有独立身份，旧提示的延迟清理不能抹掉下一次错误提示。
        let id = UUID()
        let wordID: String
        let meaningID: String
    }

    let words: [MatchingItem]
    let meanings: [MatchingItem]
    let startedAt: TimeInterval
    private(set) var finishedAt: TimeInterval?
    private(set) var selectedWordID: String?
    private(set) var selectedMeaningID: String?
    private(set) var matchedIDs: Set<String> = []
    private(set) var mistakes = 0
    private(set) var mismatch: Mismatch?

    init(items: [MatchingItem], startedAt: TimeInterval) {
        words = items.shuffled()
        var shuffledMeanings = items.shuffled()
        // 与 Web 一致：分别洗牌；若整列次序恰好相同，就旋转释义列，避免整局答案直接横向对齐。
        // 不强制每一行都错开，因此个别同一行碰巧正确仍是合法的随机布局。
        if items.count > 1, words.map(\.id) == shuffledMeanings.map(\.id) {
            shuffledMeanings.append(shuffledMeanings.removeFirst())
        }
        meanings = shuffledMeanings
        self.startedAt = startedAt
    }

    var isComplete: Bool { !words.isEmpty && matchedIDs.count == words.count }

    func elapsed(at now: TimeInterval) -> TimeInterval {
        // 完成时冻结结果，后续界面刷新不会继续累加；防止注入时钟倒退显示负数。
        max(0, (finishedAt ?? now) - startedAt)
    }

    func timeText(at now: TimeInterval) -> String {
        let seconds = Int(elapsed(at: now))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    mutating func selectWord(_ id: String, at now: TimeInterval) {
        guard !isComplete, !matchedIDs.contains(id), words.contains(where: { $0.id == id }) else { return }
        selectedWordID = selectedWordID == id ? nil : id
        checkPair(at: now)
    }

    mutating func selectMeaning(_ id: String, at now: TimeInterval) {
        guard !isComplete, !matchedIDs.contains(id), meanings.contains(where: { $0.id == id }) else { return }
        selectedMeaningID = selectedMeaningID == id ? nil : id
        checkPair(at: now)
    }

    mutating func clearMismatch(id: UUID) {
        guard mismatch?.id == id else { return }
        mismatch = nil
    }

    private mutating func checkPair(at now: TimeInterval) {
        guard let wordID = selectedWordID, let meaningID = selectedMeaningID else { return }
        // 每次完整尝试后立即清空两侧选择；错误提示不锁卡，不必等动画结束才能继续练习。
        selectedWordID = nil
        selectedMeaningID = nil
        mismatch = nil
        if wordID == meaningID {
            matchedIDs.insert(wordID)
            if isComplete { finishedAt = now }
        } else {
            mistakes += 1
            mismatch = Mismatch(wordID: wordID, meaningID: meaningID)
        }
    }
}

import Foundation

/// 循环偏好独立于「自动下一句」：单句循环锁定一句，其余模式仍遵守逐句停止偏好。
/// 不保存到账号设置，新建课文页和听写播放器都从「不循环」开始。
enum LessonLoopMode: CaseIterable {
    case off
    case sentence
    case lesson

    var next: Self {
        switch self {
        case .off: return .sentence
        case .sentence: return .lesson
        case .lesson: return .off
        }
    }

    var title: String {
        switch self {
        case .off: return "不循环"
        case .sentence: return "单句循环"
        case .lesson: return "整篇循环"
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "repeat"
        case .sentence: return "repeat.1"
        case .lesson: return "repeat.circle.fill"
        }
    }

    /// 只在真正达到结束边界后回跳，旧的结束通知不能把刚定位的新句拉回开头。
    /// 听写或 autoNext=false 设置的显式句末优先于整篇循环，不能越过题目/句子的边界。
    func repeatTarget(at positionMs: Int, durationMs: Int,
                      sentenceRange: LessonAudioRange?, playbackEndMs: Int?) -> Int? {
        switch self {
        case .off:
            return nil
        case .sentence:
            guard let range = sentenceRange?.clamped(to: durationMs), positionMs >= range.endMs else { return nil }
            return range.startMs
        case .lesson:
            guard playbackEndMs == nil, durationMs > 0, positionMs >= durationMs else { return nil }
            return 0
        }
    }
}

/// 使用毫秒保存可靠的句子区间；缺端点、倒置和零长度都表示不能进行单句循环。
/// 将验证放在纯值类型中，测试可以精确覆盖边界，不必依赖扬声器或播放 tick 的时机。
struct LessonAudioRange: Equatable {
    let startMs: Int
    let endMs: Int

    init?(sentence: LessonSentence) {
        guard sentence.hasTiming, let start = sentence.startMs, let end = sentence.endMs else { return nil }
        startMs = start
        endMs = end
    }

    private init(startMs: Int, endMs: Int) {
        self.startMs = startMs
        self.endMs = endMs
    }

    func clamped(to durationMs: Int) -> Self? {
        // 字幕可能长于媒体：末尾可以截短，但起点已在文件外时绝不能循环一个零长度区间。
        let end = min(endMs, durationMs)
        guard startMs < end else { return nil }
        return Self(startMs: startMs, endMs: end)
    }
}

import Foundation

/// 一组合成文本及其课文映射信息。sentenceRange 是 splitter 输出句子的零起点、
/// 左闭右开序号范围，例如 2..<4 对应第三、第四句；它不是字符串字符偏移量。
struct TTSPlaybackText {
    let text: String
    let sentences: [String]
    let sentenceRange: Range<Int>
}

/// prepare 可以立即开始下载，play 只开放播放权限，dispose 释放该组独占的资源。
/// done 必须在主 actor 上调用，通常代表声音真正播完，不能把网络 EOF 当作播完。
@MainActor
protocol TTSPlaybackGroup: AnyObject {
    func play()
    func dispose()
}

/// 纯领域队列：只持有当前组和下一组的合成句柄，其余内容仍以文本形式缓冲。
/// 一轮朗读使用一个实例；stop 或自然结束后不会复用，后续 append 都被忽略。
@MainActor
final class TTSPlaybackQueue {
    private let prepare: (TTSPlaybackText, @escaping () -> Void) -> any TTSPlaybackGroup
    private let finished: () -> Void
    /// 聊天默认沿用 Web 两句规则；课文已有服务端句子行，单句模式不再次拆行。
    enum Grouping { case web, lessonSentence }
    private let lookAhead: Bool
    private let grouping: Grouping
    private var splitter = TTSSentenceSplitter()
    private var sentences: [String] = []
    private var sentenceIndex = 0
    private var current: PreparedGroup?
    private var next: PreparedGroup?
    private var first = true
    private var ended = false
    private var stopped = false
    private var playing = false
    private var waitingForLookAhead = false
    private var pumping = false
    private var needsPump = false

    // 每次 prepare 都有独立的身份，不能用句子内容比较身份（课文可能有重复句子）。
    // 弱引用回调也依赖这个对象，避免“队列 -> 组 -> done -> 队列”的循环引用。
    @MainActor
    private final class PreparedGroup {
        var handle: (any TTSPlaybackGroup)?
        var preparing = true
        var doneRequested = false
    }

    init(
        prepare: @escaping (TTSPlaybackText, @escaping () -> Void) -> any TTSPlaybackGroup,
        finished: @escaping () -> Void,
        lookAhead: Bool = false,
        grouping: Grouping = .web
    ) {
        self.prepare = prepare
        self.finished = finished
        self.lookAhead = lookAhead
        self.grouping = grouping
    }

    func append(_ text: String, final: Bool = false) {
        guard !stopped, !ended, grouping == .web else { return }
        sentences.append(contentsOf: splitter.push(text, final: final))
        ended = final
        pump()
    }

    /// 课文模式的输入单位已是完整句子行；final 的空字符串只关闭输入，不生成空请求。
    /// 调用方负责保留非空行到原文索引的映射，不能用字符长度猜测当前朗读句。
    func appendSentence(_ text: String, final: Bool = false) {
        guard !stopped, !ended, grouping == .lessonSentence else { return }
        let sentence = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sentence.isEmpty { sentences.append(sentence) }
        ended = final
        pump()
    }

    func stop() {
        guard !stopped else { return }
        // 先关闭队列并摘掉句柄，再调用外部 dispose；dispose 本身也可能同步触发 done。
        stopped = true
        sentences.removeAll()
        splitter = TTSSentenceSplitter()
        let previousCurrent = current
        let previousNext = next
        current = nil
        next = nil
        playing = false
        previousCurrent?.handle?.dispose()
        previousNext?.handle?.dispose()
    }

    private func makeGroup(size: Int) -> PreparedGroup? {
        let selected = Array(sentences.prefix(size))
        sentences.removeFirst(size)
        let range = sentenceIndex..<(sentenceIndex + size)
        sentenceIndex += size
        let text = TTSPlaybackText(text: selected.joined(separator: " "), sentences: selected, sentenceRange: range)
        let slot = PreparedGroup()
        let handle = prepare(text) { [weak self, weak slot] in
            guard let self = self, let slot = slot, !self.stopped else { return }
            if slot.preparing {
                // 工厂可能同步报告无法播放。先记住结果，等它返回句柄并经过 play 闸门
                // 后再交棒，既不会丢失这次完成，也不会在工厂尚未返回时递归创建下一组。
                slot.doneRequested = true
                return
            }
            // 预合成组尚未播放时的普通 done，以及已经交棒的旧 done，都不能推进队列。
            guard self.current === slot, self.playing else { return }
            slot.doneRequested = true
            self.pump()
        }
        slot.handle = handle
        slot.preparing = false
        // prepare 内也可能触发 stop；那时句柄还未交给 current/next，必须在此补清理。
        guard !stopped else {
            handle.dispose()
            return nil
        }
        return slot
    }

    private func pump() {
        guard !stopped else { return }
        // play、prepare、dispose 都是外部代码，可能同步调用 append、stop 或 done。
        // 重入只请求再跑一轮；最外层用循环处理，避免覆盖状态或累积递归调用栈。
        if pumping {
            needsPump = true
            return
        }
        pumping = true
        defer { pumping = false }
        repeat {
            needsPump = false
            pumpOnce()
        } while needsPump && !stopped
    }

    private func pumpOnce() {
        if let completed = current, playing, completed.doneRequested {
            current = nil
            playing = false
            completed.handle?.dispose()
            needsPump = true
            return
        }

        if current == nil {
            if let prepared = next {
                current = prepared
                next = nil
            } else if !sentences.isEmpty {
                // 首组等两句或 40 scalar；之后空闲时立即冲刷已有完整句，不再等第二句。
                let size = grouping == .lessonSentence ? 1 : (first
                    ? TTSSentenceSplitter.firstGroupSize(sentences, final: ended)
                    : min(2, sentences.count))
                guard size > 0 else { return }
                waitingForLookAhead = first && lookAhead
                first = false
                current = makeGroup(size: size)
                guard !stopped else { return }
            }
            if current == nil && ended {
                stopped = true
                finished()
                return
            }
        }

        // 下载、播放或等待前瞻时，下一组都要凑满两句。final 后可预合成最后一条短句
        // 或半句；已经有 next 时绝不继续合成第三组，剩余句子留在 sentences 中。
        let groupLimit = grouping == .lessonSentence ? 1 : 2
        if current != nil && next == nil && (sentences.count >= groupLimit || (ended && !sentences.isEmpty)) {
            next = makeGroup(size: min(groupLimit, sentences.count))
            guard !stopped else { return }
        }

        // 前瞻只限制首组，第二组 prepare 已发起就能放行；这里不等待音频就绪事件。
        // final 也会放行只有一组的短回复。先置 playing，保证同步 done 能被正确接收。
        if let active = current, !playing, (!waitingForLookAhead || next != nil || ended) {
            playing = true
            waitingForLookAhead = false
            active.handle?.play()
            if active.doneRequested { needsPump = true }
        }
    }
}

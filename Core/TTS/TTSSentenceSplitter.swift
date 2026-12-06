import Foundation

/// 把多次到达的正文增量拼成完整句子；不负责网络解码，也不会按长度截断半句话。
/// 每次 push 只返回新确认的句子，尚不能确定边界的尾部留给下一次调用。
struct TTSSentenceSplitter {
    // 使用 Unicode scalar 而非 Character：组合重音符与基础字母是两个 scalar，
    // 而 Swift 的 Character 会把它们合成一个字形。这样也能正确处理跨块组合字符。
    private var pending: [Unicode.Scalar] = []

    mutating func push(_ text: String, final: Bool = false) -> [String] {
        pending.append(contentsOf: text.unicodeScalars)
        var result: [String] = []
        var sentenceStart = 0
        var index = 0

        while index < pending.count {
            guard Self.isEnding(pending[index]) else {
                index += 1
                continue
            }

            // 先收齐句末的连续标点、闭引号和空白。例如“你好。！”应一起输出；
            // “Hello! ? Next”中被空格隔开的问号也属于前句，不能另建标点句。
            let markStart = index
            var end = index
            var hasStrongEnding = false
            var hasWhitespace = false
            var hasEllipsis = false
            var previousWasDot = false
            while end < pending.count {
                let scalar = pending[end]
                if Self.isEnding(scalar) {
                    hasStrongEnding = hasStrongEnding || Self.strongEndings.contains(scalar)
                    hasEllipsis = hasEllipsis || scalar == "…" || (scalar == "." && previousWasDot)
                    previousWasDot = scalar == "."
                } else if Self.isWhitespace(scalar) {
                    hasWhitespace = true
                    previousWasDot = false
                } else if Self.closingMarks.contains(scalar) {
                    // 直引号既能开也能闭；空白后的直引号视为下一句的开引号。
                    // 紧跟句末的直引号则与前句一起留下，例如 He said "Hello."。
                    if hasWhitespace && (scalar == "\"" || scalar == "'") { break }
                    previousWasDot = false
                } else {
                    break
                }
                end += 1
            }

            // 即使中文标点无需空格，也要等下一个字符，以免下一块才送来闭引号。
            // final 会在循环结束后统一冲刷尾部，因此这里不需要猜测结尾是否完整。
            if end == pending.count { break }

            let englishBoundary = hasWhitespace
                && Self.canStartEnglishSentence(pending[end])
                && !hasEllipsis
                && !(pending[markStart] == "." && isAbbreviation(at: markStart))
            if hasStrongEnding || englishBoundary {
                let candidate = Self.string(pending[sentenceStart..<end])
                // 开头的孤立标点暂时留给正文；只有标点的输入不会生成朗读请求。
                if Self.hasBody(candidate) {
                    result.append(candidate)
                    sentenceStart = end
                }
            }
            index = end
        }

        if final {
            let remainder = Self.string(pending[sentenceStart...])
            if Self.hasBody(remainder) { result.append(remainder) }
            pending.removeAll(keepingCapacity: true)
        } else if sentenceStart > 0 {
            pending.removeFirst(sentenceStart)
        }
        return result
    }

    /// 首组只消费已经确认的句子：到两句或累计 40 个 scalar 就放行，最多两句。
    /// 两句间用于合成的空格也计入长度；一条短句只有 final 时才单独放行。
    static func firstGroupSize(_ sentences: [String], final: Bool = false) -> Int {
        var count = 0
        var length = 0
        for sentence in sentences.prefix(2) {
            if count > 0 { length += 1 }
            length += sentence.unicodeScalars.count
            count += 1
            if length >= 40 || count == 2 { return count }
        }
        return final ? count : 0
    }

    private static let strongEndings = Set("。！？；".unicodeScalars)
    private static let englishEndings = Set(".!?…".unicodeScalars)
    private static let closingMarks = Set("\"'”’」』）)]}》〉】〕〗〙〛".unicodeScalars)
    private static let openingQuotes = Set("\"'“‘「『".unicodeScalars)
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "vs", "e.g", "i.e", "etc", "a.m", "p.m"
    ]

    private static func isEnding(_ scalar: Unicode.Scalar) -> Bool {
        strongEndings.contains(scalar) || englishEndings.contains(scalar)
    }

    private static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        // ECMAScript 的空白包含 BOM；显式列出可避免 Foundation 与 Web 的空白表不同。
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A,
             0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            return true
        default:
            return false
        }
    }

    private static func canStartEnglishSentence(_ scalar: Unicode.Scalar) -> Bool {
        (65...90).contains(scalar.value) || openingQuotes.contains(scalar)
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
    }

    private func isAbbreviation(at dot: Int) -> Bool {
        // 从句点向前取字母与点组成的词。称谓忽略大小写，J. 与 U.S.A. 则通过
        // “每一段都是单字母”识别；网址内部没有“空白 + 大写”的条件，本来就不会切。
        var start = dot
        while start > 0 && (Self.isASCIILetter(pending[start - 1]) || pending[start - 1] == ".") {
            start -= 1
        }
        let word = String(String.UnicodeScalarView(pending[start..<dot])).lowercased()
        if Self.abbreviations.contains(word) { return true }
        let parts = word.split(separator: ".", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { $0.utf8.count == 1 }
    }

    private static func string(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        // 只去掉两端空白，不压缩正文中的连续空格、换行或制表符。
        let start = scalars.firstIndex { !isWhitespace($0) } ?? scalars.endIndex
        let end = scalars.lastIndex { !isWhitespace($0) }.map { $0 + 1 } ?? start
        return String(String.UnicodeScalarView(scalars[start..<end]))
    }

    private static func hasBody(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            !isWhitespace($0) && !CharacterSet.punctuationCharacters.contains($0)
        }
    }
}

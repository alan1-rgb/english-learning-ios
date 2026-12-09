import Foundation

/// UITextView 的位置使用 UTF-16；emoji、重音字母不能用 Swift 的字符数量换算。
struct LessonLookupWord: Identifiable, Equatable {
    let range: NSRange
    let text: String
    // 单词恰好占满一句（如 Hello）时，长按仍应查词；只有手柄扩选才明确进入整句模式。
    var coversSentence = false
    var id: Int { range.location }

    static func words(in english: String) -> [LessonLookupWord] {
        // 缩写、连字符与组合音标属于同一个词，标点和中文译文不成为查词目标。
        let expression = try! NSRegularExpression(pattern: "\\p{Latin}[\\p{Latin}\\p{M}]*(?:['’‐‑-]\\p{Latin}[\\p{Latin}\\p{M}]*)*")
        let source = english as NSString
        return expression.matches(in: english, range: NSRange(location: 0, length: source.length)).map {
            LessonLookupWord(range: $0.range, text: source.substring(with: $0.range))
        }
    }
}

/// 选区只存在于当前阅读页；重复词和不同长度的选区都有不同身份，不会串用上一张释义卡。
struct LessonLookupSelection: Identifiable, Equatable {
    let sentenceIndex: Int
    let word: LessonLookupWord
    var id: String { "\(sentenceIndex)-\(word.range.location)-\(word.range.length)-\(word.coversSentence)" }
    var query: String { word.text.replacingOccurrences(of: "’", with: "'") }

    func isSentence(in english: String) -> Bool {
        word.coversSentence && word.range == NSRange(location: 0, length: (english as NSString).length)
    }
}

/// 将手柄位置吸附到完整单词，纯数据计算可以直接用 XCTest 验证。
/// 两个手柄不能越过彼此：拖过另一端时保留至少一个词，避免负长度或空查询。
struct LessonTextSelection: Equatable {
    enum Handle { case start, end }
    let english: String
    private(set) var first: Int
    private(set) var last: Int
    private(set) var includesWholeSentence = false

    init?(english: String, character: Int) {
        let words = LessonLookupWord.words(in: english)
        guard let index = words.firstIndex(where: { NSLocationInRange(character, $0.range) }) else { return nil }
        self.english = english
        first = index
        last = index
    }

    /// 视图被懒加载容器重建时，从已有范围恢复；整句开头可能是引号或 emoji，不能当作单词位置。
    init?(english: String, word: LessonLookupWord) {
        let range = word.range
        let words = LessonLookupWord.words(in: english)
        guard range.location >= 0, range.length > 0, NSMaxRange(range) <= (english as NSString).length,
              let first = words.firstIndex(where: { NSIntersectionRange($0.range, range).length > 0 }),
              let last = words.lastIndex(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return nil }
        self.english = english
        self.first = first
        self.last = last
        includesWholeSentence = word.coversSentence && range == NSRange(location: 0, length: (english as NSString).length)
    }

    var word: LessonLookupWord {
        let words = LessonLookupWord.words(in: english)
        let source = english as NSString
        let range = includesWholeSentence
            ? NSRange(location: 0, length: source.length)
            : NSRange(location: words[first].range.location,
                      length: NSMaxRange(words[last].range) - words[first].range.location)
        return LessonLookupWord(range: range, text: source.substring(with: range), coversSentence: includesWholeSentence)
    }

    mutating func move(_ handle: Handle, to character: Int) {
        let words = LessonLookupWord.words(in: english)
        // 行间空白也吸附最近的词；超出英文边界会夹在首尾，不会把行内中文译文带入查询。
        let index = words.indices.min { left, right in
            distance(character, to: words[left].range) < distance(character, to: words[right].range)
        } ?? first
        switch handle {
        case .start: first = min(index, last)
        case .end: last = max(index, first)
        }
        includesWholeSentence = first == 0 && last == words.count - 1
    }

    private func distance(_ character: Int, to range: NSRange) -> Int {
        if character < range.location { return range.location - character }
        if character >= NSMaxRange(range) { return character - NSMaxRange(range) + 1 }
        return 0
    }
}

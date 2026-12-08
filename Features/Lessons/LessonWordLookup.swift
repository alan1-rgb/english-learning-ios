import Foundation

/// 词典查询保留缩写和连字符，但不把标点或中文译文作为英文单词发送。
/// NSRange 使用 UTF-16 下标，与 UITextView 的点击范围一致；不能拿 Swift 字符数替代。
struct LessonLookupWord: Identifiable, Equatable {
    let range: NSRange
    let text: String
    var id: Int { range.location }

    var url: URL { URL(string: "lesson-word://lookup/\(range.location)")! }

    static func words(in english: String) -> [LessonLookupWord] {
        // Latin 与组合音标保留 café / café 等原文，不把带重音的词截成错误查询。
        let expression = try! NSRegularExpression(pattern: "\\p{Latin}[\\p{Latin}\\p{M}]*(?:['’‐‑-]\\p{Latin}[\\p{Latin}\\p{M}]*)*")
        let source = english as NSString
        return expression.matches(in: english, range: NSRange(location: 0, length: source.length)).map {
            LessonLookupWord(range: $0.range, text: source.substring(with: $0.range))
        }
    }
}

/// sheet 的身份包含词的位置，重复出现的同一个单词也能从各自入口打开。
struct LessonLookupSelection: Identifiable, Equatable {
    let sentenceIndex: Int
    let word: LessonLookupWord
    var id: String { "\(sentenceIndex)-\(word.id)" }
    var query: String { word.text.replacingOccurrences(of: "’", with: "'") }
}

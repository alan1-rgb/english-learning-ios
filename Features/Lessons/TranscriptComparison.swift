import Foundation

/// 这里只做可解释的文本差异，不计算或展示发音分数，也不覆盖服务端返回的 score。
/// 后端公开 WORD_EDIT_DISTANCE_V1；允许参考的 Web 文件没有高亮实现，故单独说明本机规则：
/// 忽略大小写与单词间标点，保留单词内部的撇号，弯撇号按直撇号比较。
struct TranscriptComparison {
    enum Kind: Equatable { case equal, replacement, missing, extra }
    struct Change: Equatable {
        let kind: Kind
        let expected: String?
        let actual: String?
    }

    let changes: [Change]
    let isTooLong: Bool
    var differences: [Change] { changes.filter { $0.kind != .equal } }

    init(expected: String, actual: String) {
        let lhs = Self.words(expected)
        let rhs = Self.words(actual)
        // 动态规划需要 (m+1)×(n+1) 个格子；异常长文本只展示原文，不分配无界二维数组。
        guard lhs.count <= 512, rhs.count <= 512 else {
            changes = []
            isTooLong = true
            return
        }
        isTooLong = false
        var table = Array(repeating: Array(repeating: 0, count: rhs.count + 1), count: lhs.count + 1)
        for i in 0...lhs.count { table[i][0] = i }
        for j in 0...rhs.count { table[0][j] = j }
        if !lhs.isEmpty, !rhs.isEmpty {
            for i in 1...lhs.count {
                for j in 1...rhs.count {
                    let substitution = table[i - 1][j - 1] + (lhs[i - 1] == rhs[j - 1] ? 0 : 1)
                    table[i][j] = min(substitution, min(table[i - 1][j] + 1, table[i][j - 1] + 1))
                }
            }
        }
        // 从终点向前回溯。相同成本优先替换，再缺词、再多词，重复词场景的结果可重复测试。
        var i = lhs.count
        var j = rhs.count
        var reversed: [Change] = []
        while i > 0 || j > 0 {
            if i > 0, j > 0, table[i][j] == table[i - 1][j - 1] + (lhs[i - 1] == rhs[j - 1] ? 0 : 1) {
                reversed.append(Change(kind: lhs[i - 1] == rhs[j - 1] ? .equal : .replacement,
                                       expected: lhs[i - 1], actual: rhs[j - 1]))
                i -= 1
                j -= 1
            } else if i > 0, table[i][j] == table[i - 1][j] + 1 {
                reversed.append(Change(kind: .missing, expected: lhs[i - 1], actual: nil))
                i -= 1
            } else {
                reversed.append(Change(kind: .extra, expected: nil, actual: rhs[j - 1]))
                j -= 1
            }
        }
        changes = reversed.reversed()
    }

    private static func words(_ text: String) -> [String] {
        // NFC 将预组合字符与“字母 + 组合重音”统一，避免 café 的两种 Unicode 写法误报差异。
        let normalized = text.lowercased().precomposedStringWithCanonicalMapping.replacingOccurrences(of: "’", with: "'")
        // 正则只用于找出词边界；使用 NSRange 转换以正确处理非 ASCII 字符的 UTF-16 索引。
        guard let expression = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}][\\p{L}\\p{N}\\p{M}]*(?:'[\\p{L}\\p{N}][\\p{L}\\p{N}\\p{M}]*)*") else { return [] }
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        return expression.matches(in: normalized, range: range).compactMap { match in
            Range(match.range, in: normalized).map { String(normalized[$0]) }
        }
    }
}

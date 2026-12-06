import Foundation

/// 口音原始值就是 W2 查询参数；展示文案与网络协议分开，避免将中文传给服务端。
enum DictionaryAccent: String, Codable, CaseIterable, Identifiable {
    case us, uk
    var id: String { rawValue }
    var title: String { self == .us ? "美音" : "英音" }
}

/// 查词与详情共用 VocabularyMapper.WordView；BIGINT ID 必须保留字符串，不能经过浮点数。
/// 可选字段兼容 null 和省略，类型错误仍会报解码失败，避免悄悄把坏响应当成空词条。
struct DictionaryWord: Decodable, Identifiable, Equatable {
    let id: String
    let word: String
    let phonetic: String?
    let definition: String?
    let translation: String?
    let pos: String?
    let collins: Int?
    let oxford: Int?
    let bnc: Int?
    let frq: Int?
    let exchange: String?
    let tags: String?
    let source: String?

    var sourceLabel: String? {
        guard let source = DictionaryText.readable(source) else { return nil }
        return source == "youdao" ? "有道词典" : source
    }

    var isYoudao: Bool { source == "youdao" }
    var translationLines: [String] { DictionaryText.lines(translation) }
    var definitionLines: [String] { DictionaryText.lines(definition) }
    var forms: [DictionaryWordForm] { DictionaryWordForm.parse(exchange) }

    /// 列表只显示首段简释；完整详情继续展示全部释义，不能截短原始 DTO。
    var summary: String {
        let text = DictionaryText.readable(translation) ?? DictionaryText.readable(definition) ?? ""
        return text.components(separatedBy: CharacterSet(charactersIn: "\n;；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "暂无释义"
    }

    /// 全字段展示的数据准备放在纯模型中，XCTest 可检查值而不依赖 SwiftUI 内部视图树。
    var metadata: [DictionaryField] {
        var fields: [DictionaryField] = []
        if let pos = DictionaryText.readable(pos) { fields.append(DictionaryField(title: "词性", value: pos)) }
        if let tags = DictionaryText.readable(tags) { fields.append(DictionaryField(title: "标签", value: tags)) }
        if let collins = collins { fields.append(DictionaryField(title: "柯林斯星级", value: String(collins))) }
        if let oxford = oxford { fields.append(DictionaryField(title: "牛津词汇标记", value: String(oxford))) }
        if let bnc = bnc { fields.append(DictionaryField(title: "BNC 词频", value: String(bnc))) }
        if let frq = frq { fields.append(DictionaryField(title: "词频", value: String(frq))) }
        if let sourceLabel = sourceLabel { fields.append(DictionaryField(title: "来源", value: sourceLabel)) }
        fields.append(DictionaryField(title: "词条 ID", value: id))
        return fields
    }
}

struct DictionaryField: Equatable, Identifiable {
    let title: String
    let value: String
    var id: String { title }
}

/// 只在展示层转换字面转义；原始 translation/definition 保留，搜索词和接口数据不被改写。
enum DictionaryText {
    static func readable(_ value: String?) -> String? {
        guard let value = value else { return nil }
        let text = value.replacingOccurrences(of: "\\r\\n", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\r", with: "\n")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func lines(_ value: String?) -> [String] {
        (readable(value) ?? "").components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

struct DictionaryWordForm: Equatable {
    let title: String
    let values: [String]

    static func parse(_ exchange: String?) -> [DictionaryWordForm] {
        // exchange 是数据编码，不是词形推断规则。按来源顺序展示，同一编码可以包含多个变体。
        let labels = ["p": "过去式", "d": "过去分词", "i": "现在分词", "3": "第三人称单数",
                      "r": "比较级", "t": "最高级", "s": "复数", "0": "原形"]
        return (exchange ?? "").split(separator: "/").compactMap { entry in
            let pair = entry.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, let title = labels[String(pair[0]).trimmingCharacters(in: .whitespaces)] else { return nil }
            let values = pair[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !values.isEmpty else { return nil }
            return DictionaryWordForm(title: title, values: values)
        }
    }
}

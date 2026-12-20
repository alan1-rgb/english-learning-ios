import Foundation

/// 对应 BookView；ID 不参与运算，以字符串保存可避免较大的数据库 ID 丢失精度。
/// tags 是后端的原始字符串，不是标签数组；来源信息允许为空，页面会显示明确的占位文案。
struct Wordbook: Decodable, Identifiable, Equatable {
    let id: String
    let bookKey: String?
    let name: String
    let type: String?
    let source: String?
    let sourceVersion: String?
    let tags: String?
    let wordCount: Int64
    var enabled: Bool
    var newWordPriority: Int

    /// DTO 没有所有者字段。界面仅给自建类型显示编辑入口，最终权限仍由服务端判断。
    var showsMembershipControls: Bool { type == "custom" }
}

/// 词书分页与查词共用完整 WordView 字段；oxford 在后端是可空整数，并非 Bool。
struct WordbookWord: Decodable, Identifiable, Equatable {
    let id: String
    let word: String
    let phonetic: String?
    let definition: String?
    let translation: String?
    let pos: String?
    let exchange: String?
    let tags: String?
    let source: String?
    let collins: Int?
    let oxford: Int?
    let bnc: Int?
    let frq: Int?

    // 复用 W1 对字面 \n、\r\n 的转换，中文译文缺失时再展示英文释义。
    var summary: String { StudyText.readable(translation) ?? StudyText.readable(definition) ?? "暂无释义" }

    /// 只给列表使用：把释义中的真实换行折成分隔符，避免短释义也撑出多行。
    /// 不修改 translation、definition 或原有 summary，详情页仍能显示完整分段内容。
    var compactSummary: String {
        summary.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// 转换为词典词条模型，直接复用 DictionaryPronunciationModel 的真人/TTS 朗读能力，
    /// 不需要为了发声再额外发一次词条详情请求。
    var dictionaryWord: DictionaryWord {
        DictionaryWord(
            id: id,
            word: word,
            phonetic: phonetic,
            definition: definition,
            translation: translation,
            pos: pos,
            collins: collins,
            oxford: oxford,
            bnc: bnc,
            frq: frq,
            exchange: exchange,
            tags: tags,
            source: source
        )
    }
}

struct WordbookPage: Decodable {
    let items: [WordbookWord]
    let nextAfterId: String?
}

/// 词书管理与词书内单词列表的纯展示辅助：不涉及网络与状态修改，便于单元测试直接验证。
enum WordbookPresentation {
    /// 生成词书单行副文案：在一行内同时展示词数与新词优先级，既保持原型紧凑单行，
    /// 又让用户在不进入二级菜单的情况下直接看到当前优先级。
    static func rowSubtitle(for book: Wordbook) -> String {
        "\(book.wordCount) 词 · 优先级 \(book.newWordPriority)"
    }

    /// 格式化词书内单词的音标：清理空白与转义后，缺失返回 nil；
    /// 若原文未带斜杠或中括号，补齐成 `/phonetic/`，与原型和生词本保持一致。
    static func formattedPhonetic(_ raw: String?) -> String? {
        guard let text = StudyText.readable(raw) else { return nil }
        if text.hasPrefix("/") || text.hasPrefix("[") {
            return text
        }
        return "/\(text)/"
    }
}

/// 表单输入规则与 Java 校验保持一致，长度按 UTF-16 计算，中文或 emoji 不会绕过上限。
enum WordbookInput {
    static func name(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text.utf16.count <= 255 ? text : nil
    }

    static func validTag(_ value: String) -> Bool {
        value.isEmpty || (value.utf16.count <= 255 && !value.contains(where: { $0.isWhitespace }))
    }

    static let removalMessage = "移除只改变新词来源，已学词条仍按原排期复习。"
}

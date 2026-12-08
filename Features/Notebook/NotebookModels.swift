import Foundation

/// 四种筛选值直接对应后端 filter；标题只用于界面，不参与请求编码。
enum NotebookFilter: String, CaseIterable, Identifiable {
    case favorite, mistaken, paused, mastered

    var id: String { rawValue }
    var title: String {
        switch self {
        case .favorite: return "生词收藏"
        case .mistaken: return "错词"
        case .paused: return "暂停"
        case .mastered: return "掌握"
        }
    }

    var supportsPractice: Bool { self == .favorite || self == .mistaken }
}

enum NotebookStatus: String, Codable {
    case active, paused, mastered
}

/// 只建模 NotebookController 约定的 WordRow，不从正式学习接口推测额外字段。
/// ID/游标保留十进制原文；同时接受 JSON 整数，避免经过 Double 丢失大 ID 的精度。
struct NotebookWord: Decodable, Identifiable, Equatable {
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
    var favorite: Bool
    var mistaken: Bool
    var version: Int64
    let dueAt: String?
    let firstLearnedAt: String?
    var status: NotebookStatus
    let state: String?

    var summary: String { StudyText.readable(translation) ?? StudyText.readable(definition) ?? "暂无释义" }

    private enum CodingKeys: String, CodingKey {
        case id, word, phonetic, definition, translation, pos, collins, oxford, bnc, frq
        case exchange, tags, source, favorite, mistaken, version, dueAt, firstLearnedAt, status, state
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.notebookID(forKey: .id)
        word = try values.decode(String.self, forKey: .word)
        phonetic = try values.decodeIfPresent(String.self, forKey: .phonetic)
        definition = try values.decodeIfPresent(String.self, forKey: .definition)
        translation = try values.decodeIfPresent(String.self, forKey: .translation)
        pos = try values.decodeIfPresent(String.self, forKey: .pos)
        collins = try values.decodeIfPresent(Int.self, forKey: .collins)
        oxford = try values.decodeIfPresent(Int.self, forKey: .oxford)
        bnc = try values.decodeIfPresent(Int.self, forKey: .bnc)
        frq = try values.decodeIfPresent(Int.self, forKey: .frq)
        exchange = try values.decodeIfPresent(String.self, forKey: .exchange)
        tags = try values.decodeIfPresent(String.self, forKey: .tags)
        source = try values.decodeIfPresent(String.self, forKey: .source)
        favorite = try values.decode(Bool.self, forKey: .favorite)
        mistaken = try values.decode(Bool.self, forKey: .mistaken)
        version = try values.decode(Int64.self, forKey: .version)
        dueAt = try values.decodeIfPresent(String.self, forKey: .dueAt)
        firstLearnedAt = try values.decodeIfPresent(String.self, forKey: .firstLearnedAt)
        status = try values.decode(NotebookStatus.self, forKey: .status)
        state = try values.decodeIfPresent(String.self, forKey: .state)
    }
}

struct NotebookPage: Decodable {
    let items: [NotebookWord]
    let nextAfterId: String?

    private enum CodingKeys: String, CodingKey { case items, nextAfterId }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        items = try values.decode([NotebookWord].self, forKey: .items)
        // 只有服务端的空游标表示到底；短页、空页本身都不能用于判断结束。
        if try values.decodeNil(forKey: .nextAfterId) {
            nextAfterId = nil
        } else {
            let cursor = try values.notebookID(forKey: .nextAfterId)
            nextAfterId = cursor.isEmpty ? nil : cursor
        }
    }
}

struct NotebookCounts: Decodable, Equatable {
    let favorite: Int64
    let mistaken: Int64
    let paused: Int64
    let mastered: Int64

    subscript(filter: NotebookFilter) -> Int64 {
        switch filter {
        case .favorite: return favorite
        case .mistaken: return mistaken
        case .paused: return paused
        case .mastered: return mastered
        }
    }
}

struct NotebookStatusResponse: Decodable {
    let wordId: String
    let status: NotebookStatus
    let version: Int64

    private enum CodingKeys: String, CodingKey { case wordId, status, version }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        wordId = try values.notebookID(forKey: .wordId)
        status = try values.decode(NotebookStatus.self, forKey: .status)
        version = try values.decode(Int64.self, forKey: .version)
    }
}

/// 操作枚举让视图和测试共用同一条路由，避免把状态更新误发到 PATCH。
enum NotebookAction: CaseIterable, Hashable {
    case pause, master, resume, unfavorite, clearMistaken

    var title: String {
        switch self {
        case .pause: return "暂停"
        case .master: return "标记掌握"
        case .resume: return "恢复学习"
        case .unfavorite: return "取消收藏"
        case .clearMistaken: return "清除错词标记"
        }
    }

    var status: NotebookStatus? {
        switch self {
        case .pause: return .paused
        case .master: return .mastered
        case .resume: return .active
        case .unfavorite, .clearMistaken: return nil
        }
    }

    func isAvailable(for word: NotebookWord) -> Bool {
        switch self {
        case .pause: return word.status != .paused
        case .master: return word.status != .mastered
        case .resume: return word.status != .active
        case .unfavorite: return word.favorite
        case .clearMistaken: return word.mistaken
        }
    }
}

private extension KeyedDecodingContainer {
    func notebookID(forKey key: Key) throws -> String {
        if let text = try? decode(String.self, forKey: key) { return text }
        return String(try decode(Int64.self, forKey: key))
    }
}

import Foundation

/// 配对只有 GET：本地错误数和用时没有服务端提交入口，不能借用正式学习评分接口保存。
struct MatchingService {
    private let client: APIClient
    private let wordbookService: WordbookService
    static let counts = 8...12

    init(client: APIClient) {
        let scoped = client.scopedToCurrentSession()
        self.client = scoped
        wordbookService = WordbookService(client: scoped)
    }

    func books() async throws -> [Wordbook] {
        // 直接复用 3.1 的 DTO、鉴权与 GET /books，不建立第二份词书协议或本地词书缓存。
        try await wordbookService.books()
    }

    func round(source: MatchingSource, count: Int, bookId: String? = nil) async throws -> MatchingRound {
        guard Self.counts.contains(count) else {
            throw APIError.invalidRequest("每局词数必须为 8 至 12。")
        }
        var query = [
            URLQueryItem(name: "source", value: source.rawValue),
            URLQueryItem(name: "count", value: String(count))
        ]
        if source == .book {
            // 后端参数为正 Long。按整数校验而不是转 Double，大 ID 也能精确传递。
            guard let bookId = bookId, !bookId.isEmpty,
                  bookId.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int64(bookId), value > 0 else {
                throw APIError.invalidRequest("请先选择有效词书。")
            }
            query.append(URLQueryItem(name: "bookId", value: bookId))
        } else if bookId != nil {
            throw APIError.invalidRequest("只有指定词书来源可以传入 bookId。")
        }
        // 现有 APIRequestBuilder 使用 reloadIgnoringLocalCacheData，正式 APISession 禁用 URLCache；
        // 后端另返回 Cache-Control: no-store, private。这里每次调用都发请求，不复用旧题目。
        let round: MatchingRound = try await client.send(path: "api/v1/matching/round", queryItems: query)
        // 避免重复 ID 破坏 SwiftUI 卡片身份，或不一致的数量导致永远无法完成一局。
        guard round.requestedCount == count, (0...count).contains(round.availableCount),
              round.items.count == (round.availableCount < 8 ? 0 : round.availableCount),
              Set(round.items.map(\.id)).count == round.items.count,
              round.items.allSatisfy({ item in
                  !item.id.isEmpty && !item.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      && !item.meaning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { throw APIError.invalidResponse }
        return round
    }
}

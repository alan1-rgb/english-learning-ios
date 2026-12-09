import Foundation
import XCTest
@testable import EnglishLearning

final class WordbookServiceTests: XCTestCase {
    func testCompactSummaryJoinsLinesWithoutChangingOriginalText() throws {
        // 列表折行只是展示处理；验证字面换行、真实换行和空段都被压紧，原始字段仍完整保留。
        var fixture = wordbookWordFixture("101")
        let translation = "  词语\\n\\n 单词\r\n 表达  "
        fixture["translation"] = translation
        let word = try JSONDecoder().decode(WordbookWord.self, from: JSONSerialization.data(withJSONObject: fixture))
        XCTAssertEqual(word.compactSummary, "词语 · 单词 · 表达")
        XCTAssertEqual(word.translation, translation)
        // 原 summary 只解码字面转义，真实 CRLF 仍原样保留；紧凑展示不能顺手改动它。
        XCTAssertEqual(word.summary, "词语\n\n 单词\r\n 表达")
    }

    func testCompactSummaryFallsBackToDefinitionAndMissingTextPlaceholder() throws {
        // 中文释义为空时使用英文定义；中英文都没有时保留明确占位，不生成空白词条行。
        var fixture = wordbookWordFixture("101")
        fixture["translation"] = " \n "
        fixture["definition"] = "first meaning\\nsecond meaning"
        var word = try JSONDecoder().decode(WordbookWord.self, from: JSONSerialization.data(withJSONObject: fixture))
        XCTAssertEqual(word.compactSummary, "first meaning · second meaning")
        fixture["definition"] = NSNull()
        word = try JSONDecoder().decode(WordbookWord.self, from: JSONSerialization.data(withJSONObject: fixture))
        XCTAssertEqual(word.compactSummary, "暂无释义")
    }

    func testBooksDecodeEveryFieldWithoutLosingLargeStringIDOrCount() async throws {
        // ID 超过 Double 的精确整数范围；必须从 JSON 字符串原样保留，不能先转浮点数。
        let id = "9223372036854775806"
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/books")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer wordbook-test-token")
            return try wordbookJSON([wordbookFixture(id: id, count: 4_294_967_296)])
        }
        let books = try await wordbookTestService(harness).books()
        let book = try XCTUnwrap(books.first)
        XCTAssertEqual(books.count, 1)
        XCTAssertEqual(book.id, id)
        XCTAssertEqual(book.bookKey, "custom-vocabulary")
        XCTAssertEqual(book.name, "我的词书")
        XCTAssertEqual(book.type, "custom")
        XCTAssertEqual(book.source, "user")
        XCTAssertEqual(book.sourceVersion, "2026.12")
        XCTAssertEqual(book.tags, "cet4 cet6")
        XCTAssertEqual(book.wordCount, 4_294_967_296)
        XCTAssertFalse(book.enabled)
        XCTAssertEqual(book.newWordPriority, 10)
        XCTAssertTrue(book.showsMembershipControls)
    }

    func testBooksAcceptNullAndMissingOptionalMetadata() async throws {
        var nullMetadata = wordbookFixture()
        var absentMetadata = wordbookFixture(id: "43")
        // 可选字段既可能显式为 null，也可能被旧部署省略，两种格式都应能展示。
        for key in ["bookKey", "type", "source", "sourceVersion", "tags"] {
            nullMetadata[key] = NSNull()
            absentMetadata.removeValue(forKey: key)
        }
        let response = try wordbookJSON([nullMetadata, absentMetadata])
        let harness = try NetworkTestHarness { _ in response }
        let books = try await wordbookTestService(harness).books()
        XCTAssertEqual(books.count, 2)
        for book in books {
            XCTAssertNil(book.bookKey)
            XCTAssertNil(book.type)
            XCTAssertNil(book.source)
            XCTAssertNil(book.sourceVersion)
            XCTAssertNil(book.tags)
            XCTAssertEqual(book.name, "我的词书")
            XCTAssertEqual(book.wordCount, 2)
            XCTAssertFalse(book.showsMembershipControls)
        }
    }

    func testWordPageDecodesFullWordAndOpaqueCursor() async throws {
        let id = "9223372036854775805"
        let cursor = "cursor:+/=&下一页"
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/books/42/words")
            XCTAssertEqual(try wordbookQuery(request), ["limit": "50"])
            return try wordbookPage([id], next: cursor)
        }
        let page = try await wordbookTestService(harness).words(bookId: "42", afterId: nil, tag: "")
        let word = try XCTUnwrap(page.items.first)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.nextAfterId, cursor)
        XCTAssertEqual(word.id, id)
        XCTAssertEqual(word.word, "word-\(id)")
        XCTAssertEqual(word.phonetic, "/wɜːd/")
        XCTAssertEqual(word.definition, "a unit of language")
        XCTAssertEqual(word.translation, "词语\\n单词")
        XCTAssertEqual(word.pos, "n.")
        XCTAssertEqual(word.exchange, "s:words")
        XCTAssertEqual(word.tags, "cet4 cet6")
        XCTAssertEqual(word.source, "dictionary")
        XCTAssertEqual(word.collins, 3)
        XCTAssertEqual(word.oxford, 1, "oxford 是整数元数据，不能按 Bool 解码")
        XCTAssertEqual(word.bnc, 100)
        XCTAssertEqual(word.frq, 200)
        XCTAssertEqual(word.summary, "词语\n单词")
    }

    func testSelectUsesCamelCaseBodyAndAcceptsEmpty204() async throws {
        let id = "9223372036854775806"
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/me/books/\(id)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            // 在 URLProtocol 回调中读取正文：URLSession 可能用只能消费一次的输入流传递它。
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), Set(["enabled", "newWordPriority"]))
            XCTAssertEqual(body["enabled"] as? Bool, true)
            XCTAssertEqual(body["newWordPriority"] as? Int, 1000)
            XCTAssertNil(body["new_word_priority"])
            return MockHTTPResponse(statusCode: 204)
        }
        try await wordbookTestService(harness).select(bookId: id, enabled: true, priority: 1000)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testSearchSendsEqualQAndQueryAndDecodesBareArrayWithNullableWordMetadata() async throws {
        let query = "c++ & 中文/word?"
        var fixture = wordbookWordFixture("101")
        for key in ["phonetic", "definition", "translation", "pos", "exchange", "tags", "source",
                    "collins", "oxford", "bnc", "frq"] {
            fixture[key] = NSNull()
        }
        let response = try wordbookJSON([fixture])
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/words")
            XCTAssertEqual(try wordbookQuery(request), ["q": query, "query": query])
            return response
        }
        let words = try await wordbookTestService(harness).search(query: query)
        let word = try XCTUnwrap(words.first)
        XCTAssertEqual(words.count, 1)
        XCTAssertEqual(word.id, "101")
        XCTAssertNil(word.phonetic)
        XCTAssertNil(word.definition)
        XCTAssertNil(word.translation)
        XCTAssertNil(word.pos)
        XCTAssertNil(word.exchange)
        XCTAssertNil(word.tags)
        XCTAssertNil(word.source)
        XCTAssertNil(word.collins)
        XCTAssertNil(word.oxford)
        XCTAssertNil(word.bnc)
        XCTAssertNil(word.frq)
        XCTAssertEqual(word.summary, "暂无释义")
    }

    func testOldSessionCannotSendAnyWordbookRequestUsingNewAccountToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
            return try wordbookJSON([] as [[String: Any]])
        }
        let client = wordbookTestClient(harness, context: context, store: store)
        let oldService = WordbookService(client: client)
        await store.setToken("account-b")
        context.advance()
        // 模拟旧页面仍持有 service。读写入口都应在发送网络请求之前取消，避免借用新账号。
        let oldRequests: [() async throws -> Void] = [
            { _ = try await oldService.books() },
            { _ = try await oldService.create(name: "旧页面") },
            { try await oldService.select(bookId: "42", enabled: true, priority: 20) },
            { _ = try await oldService.words(bookId: "42", afterId: nil, tag: nil) },
            { _ = try await oldService.search(query: "word") },
            { try await oldService.add(bookId: "42", wordId: "101") },
            { try await oldService.remove(bookId: "42", wordId: "101") }
        ]
        for request in oldRequests {
            do {
                try await request()
                XCTFail("旧会话请求应抛出 CancellationError")
            } catch is CancellationError {
                // 会话变化属于取消，不应伪装成服务器拒绝或 JSON 解码失败。
            } catch {
                XCTFail("错误类型不符：\(error)")
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        _ = try await WordbookService(client: client).books()
        XCTAssertEqual(harness.requests.count, 1, "新页面重新绑定后应能使用新账号")
    }
}

// MARK: - 三个 Wordbook 测试文件共用的轻量支持

/// 只生成服务器 JSON，不替代生产 service；所有业务调用仍经过 APIClient 和 MockURLProtocol。
func wordbookJSON(_ value: Any, status: Int = 200) throws -> MockHTTPResponse {
    MockHTTPResponse(statusCode: status, chunks: [try JSONSerialization.data(withJSONObject: value)])
}

func wordbookFixture(id: String = "42", count: Int64 = 2,
                     enabled: Bool = false, priority: Int = 10) -> [String: Any] {
    ["id": id, "bookKey": "custom-vocabulary", "name": "我的词书", "type": "custom",
     "source": "user", "sourceVersion": "2026.12", "tags": "cet4 cet6",
     "wordCount": count, "enabled": enabled, "newWordPriority": priority]
}

func wordbookWordFixture(_ id: String) -> [String: Any] {
    ["id": id, "word": "word-\(id)", "phonetic": "/wɜːd/", "definition": "a unit of language",
     "translation": "词语\\n单词", "pos": "n.", "exchange": "s:words", "tags": "cet4 cet6",
     "source": "dictionary", "collins": 3, "oxford": 1, "bnc": 100, "frq": 200]
}

func wordbookPage(_ ids: [String], next: String? = nil) throws -> MockHTTPResponse {
    // JSON 的 null 用 NSNull 表示，避免把 Swift Optional 容器直接交给 JSONSerialization。
    let nextValue: Any = next.map { $0 as Any } ?? NSNull()
    return try wordbookJSON(["items": ids.map { wordbookWordFixture($0) }, "nextAfterId": nextValue])
}

/// 仅用来构造模型初始化所需的书和操作参数；网络响应的解码由上面的 service 测试单独验证。
func wordbookModelFixture() throws -> Wordbook {
    try JSONDecoder().decode(Wordbook.self, from: JSONSerialization.data(withJSONObject: wordbookFixture()))
}

func wordbookWordModelFixture(_ id: String) throws -> WordbookWord {
    try JSONDecoder().decode(WordbookWord.self, from: JSONSerialization.data(withJSONObject: wordbookWordFixture(id)))
}

func wordbookTestClient(_ harness: NetworkTestHarness, context: SessionContext = SessionContext(),
                        store: InMemoryTokenStore = InMemoryTokenStore(token: "wordbook-test-token")) -> APIClient {
    // 和 StudyTestSupport 一样去掉 harness 的 /api/v1，确保服务负责拼接且只拼接一次。
    APIClient(tokenStore: store, session: harness.session,
              baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
              notificationCenter: NotificationCenter(), sessionContext: context)
}

func wordbookTestService(_ harness: NetworkTestHarness) -> WordbookService {
    WordbookService(client: wordbookTestClient(harness))
}

func wordbookQuery(_ request: URLRequest) throws -> [String: String] {
    let url = try XCTUnwrap(request.url)
    let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
    var result: [String: String] = [:]
    for item in components.queryItems ?? [] {
        XCTAssertNil(result[item.name], "同名查询参数不应重复发送")
        result[item.name] = try XCTUnwrap(item.value)
    }
    return result
}

/// 按请求到达顺序返回脚本，锁只保护下标。耗尽时明确失败，不能重复最后一个响应掩盖多发请求。
final class WordbookResponseScript {
    private let lock = NSLock()
    private let responses: [MockHTTPResponse]
    private var index = 0

    init(_ responses: [MockHTTPResponse]) { self.responses = responses }

    func handle(_ request: URLRequest) -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        guard index < responses.count else {
            XCTFail("出现脚本外请求：\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return MockHTTPResponse(statusCode: 500)
        }
        defer { index += 1 }
        return responses[index]
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 学习测试共用的微型服务器。它只经 URLProtocol 返回 JSON，所有计数都由锁保护。
/// JSON 依据 Java DTO 构造，能同时检查真实 APIClient 的路径、大小写和解码行为。
final class StudyMockServer {
    var pages: [Data]
    var duePage: Data
    var previewVersion: Int64 = 7
    // 可让不同评级返回不同间隔，测试才能发现错误地一直显示 Good 间隔的实现；默认值兼容闪卡测试。
    var previewDueDates: [StudyRating: String] = [:]
    var reviewResponses: [MockHTTPResponse] = []
    var previewResponse: MockHTTPResponse?
    var wordResponse: MockHTTPResponse?
    var onReview: (() -> Void)?
    // 每种接口各自消耗响应脚本，避免一次 practice 抢走正式评分或闪卡的预设响应。
    // 测试应在请求开始前配置脚本；回调只用于通知请求已到达，不要在回调内读取本服务器的属性。
    var practiceResponses: [MockHTTPResponse] = []
    var spellingResponses: [MockHTTPResponse] = []
    var onPractice: (() -> Void)?
    var onSpelling: (() -> Void)?
    // 卡片右上角收藏按钮会读取和更新生词本收藏状态；这里提供可配置集合，既兼容既有测试，也便于验证收藏交互。
    var favoriteWordIDs: Set<String> = []
    private var recordedPracticeBodies: [Data] = []
    private var recordedSpellingBodies: [Data] = []
    private var recordedFavoriteUpdates: [(wordId: String, favorite: Bool)] = []
    private let lock = NSLock()
    private var queueReads = 0
    private var reviews = 0
    private var bodies: [Data] = []

    var reviewBodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }

    // URLProtocol 在后台调用处理器，主线程读取记录时也要加锁，避免同时读写数组。
    var practiceBodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return recordedPracticeBodies
    }

    var spellingBodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return recordedSpellingBodies
    }

    var favoriteUpdates: [(wordId: String, favorite: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return recordedFavoriteUpdates
    }

    /// practice 的完整回包必须包含 normalizedAnswer；它不能代替用户原始输入进入正式请求。
    static func practiceResult(wordId: String = "101", correct: Bool = true,
                               normalizedAnswer: String = "word-101") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "wordId": wordId, "correct": correct, "normalizedAnswer": normalizedAnswer
        ])
    }

    /// 共用正式结果的字段，闪卡默认 firstCorrect 为 null，拼写处理器会显式传入 Bool。
    /// 测试可修改此 JSON 的某个字段，模拟 HTTP 200 但回执不可信的情况。
    static func reviewResult(wordId: String = "101", version: Int64 = 8,
                             rating: StudyRating = .good, firstCorrect: Any = NSNull()) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "wordId": wordId, "version": version, "rating": rating.rawValue,
            "dueAt": "2026-12-07T00:00:00Z", "reviewedAt": "2026-12-06T00:00:00Z",
            "localDate": "2026-12-06", "timezone": "Asia/Shanghai",
            "newWordsUsed": 3, "dailyNewLimit": 20,
            "snapshot": NSNull(), "firstCorrect": firstCorrect
        ])
    }

    init(ids: [String] = ["101", "102"], schedulingEnabled: Bool = true) throws {
        pages = [try Self.queue(ids, schedulingEnabled: schedulingEnabled), try Self.queue([])]
        duePage = try Self.queue(["201"], schedulingEnabled: schedulingEnabled)
    }

    static func queue(_ ids: [String], schedulingEnabled: Bool = true) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "items": ids.map { id -> [String: Any] in
                ["wordId": id, "word": "word-\(id)", "translation": "队列释义",
                 "version": 3, "dueAt": NSNull(), "state": "NEW"]
            },
            "localDate": "2026-12-06", "timezone": "Asia/Shanghai",
            "newWordsUsed": 2, "dailyNewLimit": 20, "schedulingEnabled": schedulingEnabled,
            "source": NSNull(), "nextAfterId": NSNull()
        ])
    }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        let path = try XCTUnwrap(request.url?.path)
        switch path {
        case "/api/v1/study/queue":
            let data = pages[min(queueReads, pages.count - 1)]
            queueReads += 1
            return MockHTTPResponse(chunks: [data])
        case "/api/v1/study/due":
            return MockHTTPResponse(chunks: [duePage])
        case "/api/v1/study/spelling/practice":
            let bodyData = try requestBodyData(request)
            let index = recordedPracticeBodies.count
            recordedPracticeBodies.append(bodyData)
            onPractice?()
            if index < practiceResponses.count { return practiceResponses[index] }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let id = try XCTUnwrap(body["wordId"] as? String)
            let answer = try XCTUnwrap(body["answer"] as? String)
            // 默认词条是 word-ID；这里只生成便于测试的判定结果，不实现生产环境的拼写规则。
            let normalized = answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return MockHTTPResponse(chunks: [try Self.practiceResult(
                wordId: id, correct: normalized == "word-\(id)", normalizedAnswer: normalized
            )])
        case "/api/v1/study/spelling":
            let bodyData = try requestBodyData(request)
            let index = recordedSpellingBodies.count
            recordedSpellingBodies.append(bodyData)
            onSpelling?()
            if index < spellingResponses.count { return spellingResponses[index] }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let id = try XCTUnwrap(body["wordId"] as? String)
            let version = try XCTUnwrap(body["expectedVersion"] as? Int64)
            let rating = try XCTUnwrap(StudyRating(rawValue: XCTUnwrap(body["rating"] as? String)))
            let answer = try XCTUnwrap(body["answer"] as? String)
            let correct = answer.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "word-\(id)"
            // 正式回执独立按答案判对错，而不照抄客户端评级来推断 firstCorrect。
            // 这样客户端误发 Good + 错答案时，mock 也会像服务端一样返回 Again，暴露路径错误。
            return MockHTTPResponse(chunks: [try Self.reviewResult(
                wordId: id, version: version + 1, rating: correct ? rating : .again, firstCorrect: correct
            )])
        case "/api/v1/reviews":
            let index = reviews
            reviews += 1
            // 输入流只读取一次并保存字节，测试随后比较重试正文时不依赖已关闭的流。
            let bodyData = try requestBodyData(request)
            bodies.append(bodyData)
            onReview?()
            if index < reviewResponses.count { return reviewResponses[index] }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            let version = try XCTUnwrap(body["expectedVersion"] as? Int64)
            let data = try JSONSerialization.data(withJSONObject: [
                "wordId": try XCTUnwrap(body["wordId"]), "version": version + 1,
                "rating": try XCTUnwrap(body["rating"]), "dueAt": "2026-12-07T00:00:00Z",
                "reviewedAt": "2026-12-06T00:00:00Z", "localDate": "2026-12-06",
                "timezone": "Asia/Shanghai", "newWordsUsed": 3, "dailyNewLimit": 20,
                "snapshot": NSNull(), "firstCorrect": NSNull()
            ])
            return MockHTTPResponse(chunks: [data])
        case "/api/v1/me/words":
            // 卡片收藏按钮通过 NotebookService.wordState 依次查询各分类；仅 favorite 分类返回已收藏词条。
            let queryItems = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
            let filter = queryItems?.first { $0.name == "filter" }?.value
            let rows: [[String: Any]] = filter == "favorite"
                ? favoriteWordIDs.sorted().map { notebookWordFixture($0, version: 7, status: .active, favorite: true, mistaken: false) }
                : []
            let data = try JSONSerialization.data(withJSONObject: ["items": rows, "nextAfterId": NSNull()])
            return MockHTTPResponse(chunks: [data])
        default:
            let parts = path.split(separator: "/")
            if path.hasPrefix("/api/v1/me/words/"), request.httpMethod == "PATCH" {
                let id = String(try XCTUnwrap(parts.last))
                let bodyData = try requestBodyData(request)
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
                let favorite = try XCTUnwrap(body["favorite"] as? Bool)
                if favorite {
                    favoriteWordIDs.insert(id)
                } else {
                    favoriteWordIDs.remove(id)
                }
                recordedFavoriteUpdates.append((wordId: id, favorite: favorite))
                return MockHTTPResponse(statusCode: 204)
            }
            if path.hasPrefix("/api/v1/words/") {
                if let response = wordResponse { return response }
                let id = String(try XCTUnwrap(parts.last))
                let data = try JSONSerialization.data(withJSONObject: [
                    "id": id, "word": "word-\(id)", "phonetic": "/wɜːd/", "translation": "中文释义",
                    "definition": "a unit of language", "pos": "n."
                ])
                return MockHTTPResponse(chunks: [data])
            }
            if path.hasPrefix("/api/v1/study/cards/"), path.hasSuffix("/preview") {
                if let response = previewResponse { return response }
                let id = String(parts[parts.count - 2])
                let ratings = Dictionary(uniqueKeysWithValues: StudyRating.allCases.map { rating in
                    (rating.previewKey, [
                        "due": previewDueDates[rating] ?? "2026-12-06T00:10:00.000Z",
                        "lastReview": "2026-12-06T00:00:00Z"
                    ])
                })
                let data = try JSONSerialization.data(withJSONObject: [
                    "wordId": id, "version": previewVersion, "ratings": ratings
                ])
                return MockHTTPResponse(chunks: [data])
            }
            XCTFail("未预期的路径：\(path)")
            return MockHTTPResponse(statusCode: 404)
        }
    }
}

/// baseURL 特意移除通用测试 harness 的 /api/v1，验证业务服务自己携带版本前缀且不重复。
func studyTestService(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> StudyService {
    StudyService(client: APIClient(
        tokenStore: InMemoryTokenStore(token: "study-test-token"), session: harness.session,
        baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
        notificationCenter: NotificationCenter(), sessionContext: context
    ))
}

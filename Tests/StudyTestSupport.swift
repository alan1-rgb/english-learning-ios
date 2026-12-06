import Foundation
import XCTest
@testable import EnglishLearning

/// 学习测试共用的微型服务器。它只经 URLProtocol 返回 JSON，所有计数都由锁保护。
/// JSON 依据 Java DTO 构造，能同时检查真实 APIClient 的路径、大小写和解码行为。
final class StudyMockServer {
    var pages: [Data]
    var duePage: Data
    var previewVersion: Int64 = 7
    var reviewResponses: [MockHTTPResponse] = []
    var previewResponse: MockHTTPResponse?
    var wordResponse: MockHTTPResponse?
    var onReview: (() -> Void)?
    private let lock = NSLock()
    private var queueReads = 0
    private var reviews = 0
    private var bodies: [Data] = []

    var reviewBodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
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
        default:
            let parts = path.split(separator: "/")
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
                let snapshot = ["due": "2026-12-06T00:10:00.000Z", "lastReview": "2026-12-06T00:00:00Z"]
                let data = try JSONSerialization.data(withJSONObject: [
                    "wordId": id, "version": previewVersion,
                    "ratings": Dictionary(uniqueKeysWithValues: StudyRating.allCases.map { ($0.previewKey, snapshot) })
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

import Foundation
import XCTest
@testable import EnglishLearning

/// 这些辅助方法只准备服务器 JSON，不伪造业务服务。
/// 每次测试仍由真正的 APIClient 发起请求，再由 MockURLProtocol 在进程内拦截。
func grammarJSON(_ value: Any, status: Int = 200) throws -> MockHTTPResponse {
    MockHTTPResponse(statusCode: status, chunks: [try JSONSerialization.data(withJSONObject: value)])
}

func grammarPointSummary(_ id: String = "42", category: String = "时态", title: String = "一般现在时") -> [String: Any] {
    ["id": id, "category": category, "title": title]
}

func grammarSummary(_ id: String = "42", first: Int64 = 0, correct: Int64 = 0,
                    retries: Int64 = 0, retryCorrect: Int64 = 0) -> [String: Any] {
    ["pointId": id, "category": "汇总中的类别", "title": "汇总中的标题",
     "firstAttempts": first, "firstCorrect": correct, "retries": retries, "retryCorrect": retryCorrect]
}

func grammarAttempt(_ id: String = "301", exerciseId: String = "101", version: Int = 1,
                    answer: String = "goes", correct: Bool = true, first: Bool = true,
                    createdAt: String = "2026-12-06T10:00:00Z") -> [String: Any] {
    ["id": id, "exerciseId": exerciseId, "exerciseVersion": version, "answer": answer,
     "correct": correct, "firstAttempt": first, "expectedAnswer": "goes",
     "explanation": "第三人称单数使用 goes。", "createdAt": createdAt]
}

func grammarExercise(_ id: String = "101", type: String = "FILL", version: Int = 1,
                     options: [String] = [], history: [[String: Any]] = []) -> [String: Any] {
    ["id": id, "type": type, "prompt": "She ___ to school.", "options": options,
     "version": version, "history": history]
}

func grammarPoint(_ id: String = "42", exercises: [[String: Any]] = [grammarExercise()]) -> [String: Any] {
    ["id": id, "category": "时态", "title": "一般现在时", "explanation": "描述经常发生的动作。",
     "examples": [["text": "She goes to school.", "translation": "她去上学。"]],
     "commonMistakes": "注意第三人称单数。", "exercises": exercises]
}

func grammarTestClient(_ harness: NetworkTestHarness, context: SessionContext = SessionContext(),
                       store: InMemoryTokenStore = InMemoryTokenStore(token: "grammar-test-token")) -> APIClient {
    // harness 默认含 /api/v1；移到主机根目录，让生产服务自行拼接完整路径，防止重复前缀。
    APIClient(tokenStore: store, session: harness.session,
              baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
              notificationCenter: NotificationCenter(), sessionContext: context)
}

func grammarTestService(_ harness: NetworkTestHarness) -> GrammarService {
    GrammarService(client: grammarTestClient(harness))
}

/// 只对没有网络行为的纯计算测试直接解码。服务和页面模型测试必须走真实网络客户端。
func grammarDecode<T: Decodable>(_ type: T.Type, _ value: Any) throws -> T {
    try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
}

/// 请求可能在 URLSession 的后台线程到达，锁保护脚本下标及已读取的 POST 正文。
/// 正文流只能读取一次，因此在处理器里保存结果；之后的断言只读取保存好的字典。
final class GrammarResponseScript {
    private let lock = NSLock()
    private let responses: [MockHTTPResponse]
    private var index = 0
    private var bodies: [[String: String]] = []

    init(_ responses: [MockHTTPResponse]) { self.responses = responses }

    var postBodies: [[String: String]] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        if request.httpMethod == "POST" {
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String])
            bodies.append(body)
        }
        guard index < responses.count else {
            XCTFail("出现脚本外请求：\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return MockHTTPResponse(statusCode: 500)
        }
        defer { index += 1 }
        return responses[index]
    }
}

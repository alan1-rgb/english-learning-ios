import Foundation
import XCTest
@testable import EnglishLearning

/// 测试仍通过生产 APIClient 收发 JSON，仅用 URLProtocol 拦截网络，不访问真实账号。
func speakingTasksJSON(_ value: Any, status: Int = 200) throws -> MockHTTPResponse {
    MockHTTPResponse(statusCode: status, chunks: [try JSONSerialization.data(withJSONObject: value)])
}

func speakingTasksTestClient(_ harness: NetworkTestHarness, context: SessionContext = SessionContext(),
                             store: InMemoryTokenStore = InMemoryTokenStore(token: "speaking-test-token")) -> APIClient {
    // 去掉测试工具默认的 /api/v1，完整业务路径由服务本身提供，避免重复前缀漏测。
    APIClient(tokenStore: store, session: harness.session,
              baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
              notificationCenter: NotificationCenter(), sessionContext: context)
}

func speakingTasksTestService(_ harness: NetworkTestHarness) -> SpeakingTasksService {
    SpeakingTasksService(client: speakingTasksTestClient(harness))
}

/// 夹具沿用真实 DTO 的形状：任务用 slug，完成记录用字符串大整数，句型快照是字符串。
func speakingTaskJSON(_ id: String = "daily-cafe", category: String = "生活", title: String = "咖啡店点单",
                      version: Int = 1) -> [String: Any] {
    ["id": id, "version": version, "category": category, "title": title,
     "scenario": "在咖啡店点单并确认价格。", "goal": "独立完成点单。",
     "patterns": ["I'd like a coffee, please.", "How much is it?", "Thank you."]]
}

func speakingCompletionJSON(_ id: String = "301", taskId: String = "daily-cafe", version: Int = 1,
                            rating: Int = 3, reflection: String = "下次练习语速。",
                            createdAt: String = "2026-12-06T10:00:00Z") -> [String: Any] {
    ["id": id, "taskId": taskId, "templateVersion": version, "title": "完成时的标题",
     "targetPatterns": "I'd like a coffee, please.\nHow much is it?",
     "selfRating": rating, "reflection": reflection, "createdAt": createdAt]
}

/// 只为创建已有目录中的详情状态解码任务；服务、列表和提交测试仍走 mock 网络链路。
func speakingTaskFixture(version: Int = 1) throws -> SpeakingTask {
    try JSONDecoder().decode(SpeakingTask.self, from: JSONSerialization.data(withJSONObject: speakingTaskJSON(version: version)))
}

/// URLSession 可在后台线程读取正文流，因此脚本用锁保护响应下标和已读取的正文。
/// 正文流只消费一次，断言时比较保存的 JSON 数据，不再次打开同一个流。
final class SpeakingTasksResponseScript {
    private let lock = NSLock()
    private let responses: [MockHTTPResponse]
    private var index = 0
    private var bodies: [Data] = []

    init(_ responses: [MockHTTPResponse]) { self.responses = responses }

    var postBodies: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        if request.httpMethod == "POST" { bodies.append(try requestBodyData(request)) }
        guard index < responses.count else {
            XCTFail("出现脚本外请求：\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            return MockHTTPResponse(statusCode: 500)
        }
        defer { index += 1 }
        return responses[index]
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 各测试使用独立 URLProtocol host；真实 APIClient 仍负责鉴权、HTTP 校验和 JSON 编解码。
func dictationTestClient(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> APIClient {
    APIClient(tokenStore: InMemoryTokenStore(token: "dictation-test-token"), session: harness.session,
              baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
              notificationCenter: NotificationCenter(), sessionContext: context)
}

/// 用独立 JSON 夹具定义契约，不通过生产 Codable 模型生成响应，以免测试和实现共享字段错误。
func dictationAttemptData(id: String = "9007199254740993", version: Int = 3, index: Int = 0,
                          answer: String = "  hello world  ", correct: Bool = true,
                          firstAttempt: Bool = true, createdAt: String = "2026-12-06T12:00:00.123Z") throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "id": id, "contentVersion": version, "sentenceIndex": index, "answer": answer,
        "expectedText": "Hello, world!", "correct": correct, "firstAttempt": firstAttempt,
        "diff": [
            ["type": "MATCH", "expected": "hello", "actual": "hello"],
            ["type": "MATCH", "expected": "world", "actual": "world"]
        ], "createdAt": createdAt
    ])
}

func dictationTestLesson(version: Int = 3, sentences: [LessonSentence]? = nil) -> LessonDetail {
    LessonDetail(id: "10", courseId: "2", title: "听写测试课文", version: version,
                 sentences: sentences ?? [
                    LessonSentence(text: "Hello, world!", translation: "你好，世界！", startMs: 100, endMs: 500),
                    LessonSentence(text: "Good morning.", translation: "早上好。", startMs: 700, endMs: 1_000)
                 ], progress: nil)
}

/// 回调可能在后台线程执行，用锁保护调用序号，让网络失败／恢复场景在并行测试中也可重复。
final class DictationRequestCounter {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

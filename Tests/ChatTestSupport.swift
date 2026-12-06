import Foundation
import XCTest
@testable import EnglishLearning

/// 夹具逐项使用后端 DTO 的 camelCase 字段；所有测试通过 URLProtocol，不请求部署环境。
let chatTestConversationId = "1bd97329-99ed-4c44-bec6-b232f00cb24d"

func chatSummaryFixture(
    id: String = chatTestConversationId, scenarioId: String = "free", title: String = "自由对话",
    createdAt: String = "2026-12-01T08:00:00Z", updatedAt: String = "2026-12-06T08:00:00Z"
) -> [String: Any] {
    ["id": id, "scenarioId": scenarioId, "title": title, "scenario": "围绕用户选择的话题自由交流。",
     "goal": "自然回应用户的问题。", "createdAt": createdAt, "updatedAt": updatedAt]
}

func chatDetailFixture(id: String = chatTestConversationId, scenarioId: String = "free",
                       turns: [[String: Any]] = []) -> [String: Any] {
    var detail = chatSummaryFixture(id: id, scenarioId: scenarioId)
    detail["turns"] = turns
    return detail
}

func chatTurnFixture(id: String = "9007199254740993", status: String = "completed") -> [String: Any] {
    var turn: [String: Any] = [
        "id": id, "userText": "I like coffee.", "reply": NSNull(),
        "suggestion": NSNull(), "status": status, "createdAt": "2026-12-06T08:00:30.123Z",
        "images": [], "audioId": NSNull(), "audioUrl": NSNull(), "replyLanguage": "english",
        "pronunciationFeedback": NSNull(), "pronunciationIssues": []
    ]
    if status == "completed" { turn["reply"] = "How do you make it?" }
    return turn
}

func chatScenariosFixture() -> [[String: Any]] {
    [["id": "free", "title": "自由对话", "scenario": "自由交流", "goal": "自然回应"],
     ["id": "coffee", "title": "咖啡店", "scenario": "点一杯咖啡", "goal": "练习表达偏好"]]
}

func chatCapabilitiesFixture(configured: Bool = true, transcription: Bool = false,
                             vision: Bool = false) -> [String: Any] {
    ["configured": configured, "transcriptionAvailable": transcription, "visionAvailable": vision,
     "contextRounds": 6, "maxTextLength": 2_000]
}

func chatJSON(_ value: Any, statusCode: Int = 200) throws -> MockHTTPResponse {
    MockHTTPResponse(statusCode: statusCode, chunks: [try JSONSerialization.data(withJSONObject: value)])
}

func chatTestService(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> ChatService {
    ChatService(client: APIClient(
        tokenStore: InMemoryTokenStore(token: "chat-test-token"), session: harness.session,
        // 服务自己带 api/v1，测试 origin 不含前缀，以便抓出重复拼接路径的问题。
        baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
        notificationCenter: NotificationCenter(), sessionContext: context
    ))
}

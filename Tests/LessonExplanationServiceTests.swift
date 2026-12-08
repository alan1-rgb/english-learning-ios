import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实 APIClient/SSEClient 与 URLProtocol 检查契约；不调用部署环境或真实 AI。
@MainActor
final class LessonExplanationServiceTests: XCTestCase {
    func testStreamPostsWebSourceContractAndAllowsSlowFirstChunk() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/ai/grammar-explanations/stream")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer explanation-test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            XCTAssertEqual(request.timeoutInterval, 120)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["exerciseId", "exerciseVersion", "lessonId", "contentVersion", "sentenceIndex"])
            XCTAssertTrue(body["exerciseId"] is NSNull)
            XCTAssertTrue(body["exerciseVersion"] is NSNull)
            XCTAssertEqual(body["lessonId"] as? String, "9223372036854775806")
            XCTAssertEqual(body["contentVersion"] as? Int, 100)
            XCTAssertEqual(body["sentenceIndex"] as? Int, 0)
            // 每个字节单独到达，验证汉字和 SSE 行被分块时仍由既有 parser 正确组装。
            let wire = "event: result\ndata: \(explanationReadyFixture)\n\n"
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: wire.utf8.map { Data([$0]) })
        }
        let service = makeService(harness)
        let connection = try service.connect(makeTarget())
        defer { connection.cancel() }
        var events: [SSEEvent] = []
        for await event in connection.events { events.append(try event.get()) }
        XCTAssertEqual(events.count, 1)
        guard case .result(let content) = try LessonExplanationEvent.parse(XCTUnwrap(events.first)) else {
            return XCTFail("应收到正式 result")
        }
        XCTAssertEqual(content.explanation?.grammarPoints, ["注意时态。"])
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testInvalidSourceAndOldSessionNeverSendRequest() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in XCTFail("非法来源或旧会话不得发请求"); return MockHTTPResponse() }
        let service = makeService(harness, context: context)
        for target in [makeTarget(id: "../7"), makeTarget(version: 101), makeTarget(index: 200)] {
            XCTAssertThrowsError(try service.connect(target))
        }
        context.advance()
        let connection = try service.connect(makeTarget())
        defer { connection.cancel() }
        for await _ in connection.events { XCTFail("旧会话不应交付数据") }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testClosingBeforeFirstChunkCancelsActualConnection() async throws {
        let started = expectation(description: "SSE 已建立但尚无首字")
        let stopped = expectation(description: "关闭实际网络连接")
        let harness = try NetworkTestHarness { _ in
            started.fulfill()
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], keepsConnectionOpen: true,
                                    onStop: { stopped.fulfill() })
        }
        let model = LessonExplanationModel(service: makeService(harness))
        model.open(makeTarget())
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isGenerating)
        XCTAssertTrue(model.preview.isEmpty)
        model.close()
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertNil(model.target)
        XCTAssertFalse(model.isGenerating)
    }

    private func makeService(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> LessonExplanationService {
        LessonExplanationService(client: APIClient(
            tokenStore: InMemoryTokenStore(token: "explanation-test-token"), session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(), sessionContext: context
        ))
    }

    private func makeTarget(id: String = "9223372036854775806", version: Int = 100, index: Int = 0) -> LessonExplanationTarget {
        let sentence = LessonSentence(text: "Hello.", translation: "你好。", startMs: nil, endMs: nil)
        return LessonExplanationTarget(lesson: LessonDetail(id: id, courseId: "1", title: "课文", version: version,
                                                             sentences: [sentence], progress: nil), index: index)
    }
}

final class LessonExplanationParsingTests: XCTestCase {
    func testPreviewAcrossEveryScalarBoundaryHidesJSONAndDecodesEscapes() {
        let raw = #"{"structure":"句法：\"主谓\"\n中文 😀","grammarPoints":["语法一","语法二"],"pitfalls":["易错点"]}"#
        let scalars = Array(raw.unicodeScalars)
        for boundary in 0...scalars.count {
            var parser = LessonExplanationPreview()
            _ = parser.append(String(String.UnicodeScalarView(scalars.prefix(boundary))))
            XCTAssertEqual(parser.append(String(String.UnicodeScalarView(scalars.dropFirst(boundary)))),
                           "句法：\"主谓\"\n中文 😀\n\n语法一\n\n语法二\n\n易错点")
        }
        var parser = LessonExplanationPreview()
        XCTAssertEqual(parser.append(#"{"unknown":"不要显示的未知字段"}"#), "")
    }

    func testPreviewWaitsForUnicodeSurrogatePair() {
        var parser = LessonExplanationPreview()
        XCTAssertEqual(parser.append(#"{"structure":"中文 \uD83D"#), "中文 ")
        XCTAssertEqual(parser.append(#"\uDE00！","grammarPoints":["语法"],"pitfalls":["易错"]}"#),
                       "中文 😀！\n\n语法\n\n易错")
    }

    func testResultValidatesThreeSectionsAndRejectsDifferentStreamContent() throws {
        let content = try LessonExplanationContent.decode(Data(explanationReadyFixture.utf8))
        let raw = #"{"structure":"主谓结构。","grammarPoints":["注意时态。"],"pitfalls":["不要漏掉主语。"]}"#
        XCTAssertNoThrow(try content.validate(raw: raw, hasDelta: true))
        XCTAssertNoThrow(try content.validate(raw: "```json\n" + raw + "\n```", hasDelta: true))
        XCTAssertNoThrow(try content.validate(raw: "", hasDelta: false), "缓存命中可以只有 result")
        XCTAssertThrowsError(try content.validate(raw: raw.replacingOccurrences(of: "主谓", with: "主宾"), hasDelta: true))
        XCTAssertThrowsError(try content.validate(raw: raw + "{}", hasDelta: true))
        XCTAssertThrowsError(try content.validate(raw: "[" + raw + "]", hasDelta: true))
        XCTAssertThrowsError(try content.validate(raw: String(raw.dropLast()), hasDelta: true))
    }

    func testUnavailableResultAndMalformedEvents() throws {
        for status in ["busy", "unavailable", "not_configured"] {
            let content = try LessonExplanationContent.decode(Data("{\"status\":\"\(status)\",\"message\":\"稍后重试\",\"explanation\":null,\"cached\":false}".utf8))
            XCTAssertNil(content.explanation)
            XCTAssertEqual(content.status, status)
        }
        for event in [SSEEvent(event: "done", data: "{}"),
                      SSEEvent(event: "reset", data: #"{"text":""}"#),
                      SSEEvent(event: "delta", data: #"{"text":null}"#),
                      SSEEvent(event: "error", data: #"{"code":401,"message":"登录失效"}"#),
                      SSEEvent(event: "result", data: #"{"status":"ready","message":"","explanation":null,"cached":false}"#)] {
            XCTAssertThrowsError(try LessonExplanationEvent.parse(event))
        }
        let malformed = explanationReadyFixture.replacingOccurrences(of: "[\"注意时态。\"]", with: "[]")
        XCTAssertThrowsError(try LessonExplanationContent.decode(Data(malformed.utf8)))
    }
}

private let explanationReadyFixture = #"{"status":"ready","message":"已就绪","explanation":{"structure":"主谓结构。","grammarPoints":["注意时态。"],"pitfalls":["不要漏掉主语。"]},"cached":false}"#

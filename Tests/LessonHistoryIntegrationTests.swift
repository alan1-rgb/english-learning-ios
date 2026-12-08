import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真实阅读模型和 mock HTTP 验证接线，防止只有存储单测通过、实际打开却没有记录。
@MainActor
final class LessonHistoryIntegrationTests: XCTestCase {
    func testOpeningRecordsSnapshotWithoutAdditionalProgressWrite() async throws {
        let suite = "LessonHistoryIntegrationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = LessonHistoryStore(defaults: defaults, origin: "https://example.test")
        history.activate(username: "reader", token: "token")
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            if request.httpMethod == "PUT" { return MockHTTPResponse(statusCode: 204) }
            return MockHTTPResponse(chunks: [Data(Self.lessonJSON.utf8)])
        }
        let service = makeService(harness, history: history)
        let model = LessonModel(lessonId: "10", service: service)
        await model.activate()
        XCTAssertEqual(history.entries.first?.id, "10")
        XCTAssertEqual(history.entries.first?.courseId, "7", "首页必须保留返回同一课程所需的 ID")
        XCTAssertEqual(history.entries.first?.status, .learning)
        XCTAssertEqual(harness.requests.map { $0.httpMethod }, ["GET", "GET"], "记录历史不能增加进度写入")
        // 用户标记完成会走原有进度保存；历史仍只反映正文 GET 的已知快照。
        await model.markCompleted()
        XCTAssertTrue(model.completed)
        XCTAssertEqual(history.entries.first?.status, .learning)
        model.deactivate()
        await service.progressSaver(lessonId: "10").flush()
    }

    func testFailedOpeningCreatesNoHistoryAndOldServiceCannotWriteNewAccount() async throws {
        let suite = "LessonHistoryIntegrationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = LessonHistoryStore(defaults: defaults)
        history.activate(username: "first", token: "first-token")
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 500) }
        let service = makeService(harness, history: history)
        let model = LessonModel(lessonId: "10", service: service)
        await model.activate()
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(history.entries.isEmpty)
        model.deactivate()
        history.activate(username: "second", token: "second-token")
        let lesson = try JSONDecoder().decode(LessonDetail.self, from: Data(Self.lessonJSON.utf8))
        service.recordOpened(lesson)
        XCTAssertTrue(history.entries.isEmpty, "旧页面持有的服务必须拒绝写入新账号")
    }

    private func makeService(_ harness: NetworkTestHarness, history: LessonHistoryStore) -> LessonsService {
        LessonsService(client: APIClient(
            tokenStore: InMemoryTokenStore(token: "token"), session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(), sessionContext: SessionContext()
        ), history: history)
    }

    private static let lessonJSON = #"{"id":"10","courseId":"7","title":"A day","version":3,"sentences":[{"text":"Hello.","translation":"你好。","startMs":null,"endMs":null}],"progress":{"contentVersion":3,"sentenceIndex":0,"positionMs":0,"completed":false}}"#
}

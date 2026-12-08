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

    func testHistoryRowCanReopenLessonThroughSharedService() async throws {
        let suite = "LessonHistoryIntegrationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = LessonHistoryStore(defaults: defaults)
        history.activate(username: "reader", token: "token")
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "PUT" || request.url?.path.hasSuffix("/media") == true {
                return MockHTTPResponse(statusCode: 204)
            }
            return MockHTTPResponse(chunks: [Data(Self.lessonJSON.utf8)])
        }
        let service = makeService(harness, history: history)
        let original = LessonModel(lessonId: "10", service: service)
        await original.activate()
        original.deactivate()
        await service.progressSaver(lessonId: "10").flush()

        // 读取页面实际使用的行，再把该行 ID 传给真实阅读模型，验证历史入口可重新加载正文。
        let page = LearningHistoryPresentation(entries: history.entries)
        let row = try XCTUnwrap(page.rows.first)
        XCTAssertEqual(row.courseId, "7")
        XCTAssertNil(page.emptyMessage)
        let reopened = LessonModel(lessonId: row.id, service: service)
        await reopened.activate()
        XCTAssertEqual(reopened.lesson?.id, row.id)
        XCTAssertEqual(reopened.lesson?.title, row.title)
        XCTAssertNil(reopened.errorMessage)
        XCTAssertEqual(history.entries.count, 1, "从历史重开应更新原记录，不生成重复项")
        XCTAssertEqual(harness.requests.filter {
            $0.httpMethod == "GET" && $0.url?.path == "/api/v1/lessons/10"
        }.count, 2, "历史入口应重新读取正文，而不是展示存储中的旧快照")
        reopened.deactivate()
        await service.progressSaver(lessonId: row.id).flush()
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

    func testTwoEntrancesReloadProgressAndIgnoreLateOldPageLifecycle() async throws {
        let suite = "LessonHistoryIntegrationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = LessonHistoryStore(defaults: defaults)
        history.activate(username: "reader", token: "token")
        var stored: LessonProgress?
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "PUT" {
                stored = try JSONDecoder().decode(LessonProgress.self, from: requestBodyData(request))
                return MockHTTPResponse(statusCode: 204)
            }
            if request.url?.path.hasSuffix("/media") == true { return MockHTTPResponse(statusCode: 204) }
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.lessonJSON.utf8)) as? [String: Any])
            if let stored = stored { json["progress"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stored)) }
            return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
        }
        let service = makeService(harness, history: history)
        let tab = LessonModel(lessonId: "10", service: service)
        let home = LessonModel(lessonId: "10", service: service)
        await tab.activate()
        await home.activate()
        XCTAssertFalse(tab.isActive, "新入口必须同步停用旧入口，不依赖 SwiftUI 回调先后顺序")
        await home.markCompleted()
        tab.deactivate()
        tab.suspend()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertEqual(stored?.completed, true, "旧页面迟到的离页与后台通知不得覆盖新进度")
        await tab.activate()
        XCTAssertFalse(home.isActive)
        XCTAssertTrue(tab.completed, "恢复保留页面必须重新取得另一入口保存的完成标记")
        XCTAssertEqual(history.entries.first?.status, .completed)
        tab.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertEqual(stored?.completed, true)
    }

    func testReentryFailureDoesNotRestoreOldVersionOrOverwriteNewHistory() async throws {
        let suite = "LessonHistoryIntegrationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = LessonHistoryStore(defaults: defaults)
        history.activate(username: "reader", token: "token")
        var version = 3
        var fail = false
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "PUT" || request.url?.path.hasSuffix("/media") == true {
                return MockHTTPResponse(statusCode: 204)
            }
            if fail { return MockHTTPResponse(statusCode: 500) }
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(Self.lessonJSON.utf8)) as? [String: Any])
            json["version"] = version
            json["progress"] = ["contentVersion": version, "sentenceIndex": 0, "positionMs": 0, "completed": true]
            return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
        }
        let service = makeService(harness, history: history)
        let tab = LessonModel(lessonId: "10", service: service)
        let home = LessonModel(lessonId: "10", service: service)
        await tab.activate()
        version = 4
        await home.activate()
        XCTAssertEqual(history.entries.first?.version, 4)
        fail = true
        await tab.activate()
        XCTAssertNil(tab.lesson, "恢复失败时不能继续用旧版本阅读、保存进度")
        XCTAssertNotNil(tab.errorMessage)
        XCTAssertEqual(history.entries.first?.version, 4)
        XCTAssertEqual(history.entries.first?.status, .completed)
        await service.progressSaver(lessonId: "10").flush()
        let writes = harness.requests.filter { $0.httpMethod == "PUT" }.count
        tab.deactivate()
        await service.progressSaver(lessonId: "10").flush()
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "PUT" }.count, writes)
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

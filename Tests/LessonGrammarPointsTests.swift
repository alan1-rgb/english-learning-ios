import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真实 LessonsService 和 APIClient 驱动入口显隐，只有 HTTP 响应由测试替代。
/// 这样不仅检查空数组判断，也能发现路径、鉴权或 JSON 解码让入口始终消失的问题。
@MainActor
final class LessonGrammarPointsTests: XCTestCase {
    func testLinkedLessonShowsEntryAndLoadsExistingGrammarDetail() async throws {
        let lessonId = "9223372036854775806"
        let pointId = "9223372036854775805"
        let script = GrammarResponseScript([
            try grammarJSON([grammarPointSummary(pointId), grammarPointSummary("3", category: "从句")]),
            try grammarJSON(grammarPoint(pointId))
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let service = LessonsService(client: grammarTestClient(harness))
        let model = LessonGrammarPointsModel(lessonId: lessonId, service: service)
        XCTAssertFalse(model.showsEntry, "响应到达前不能凭空显示入口")

        await model.refresh()

        XCTAssertTrue(model.showsEntry)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.points.map(\.id), [pointId, "3"], "保留服务端列表顺序和字符串 ID 精度")
        XCTAssertEqual(model.points.first?.title, "一般现在时")
        XCTAssertEqual(model.points.last?.category, "从句")
        // 卡片导航使用同一摘要 ID 和服务创建 GrammarDetailView；这里验证其现有详情模型可读取内容。
        let selectedPoint = try XCTUnwrap(model.points.first)
        let detail = GrammarDetailModel(pointId: selectedPoint.id, service: model.grammarService)
        await detail.loadIfNeeded()
        XCTAssertEqual(detail.point?.id, pointId)
        XCTAssertEqual(detail.point?.explanation, "描述经常发生的动作。")
        XCTAssertNil(detail.errorMessage)
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/lessons/\(lessonId)/grammar-points", "/api/v1/grammar-points/\(pointId)"
        ])
        for request in harness.requests {
            XCTAssertEqual(request.httpMethod, "GET", "浏览关联关系不能发送管理用的写请求")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer grammar-test-token")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
        }
    }

    func testUnlinkedLessonHidesEntryWithoutError() async throws {
        let harness = try NetworkTestHarness { _ in try grammarJSON([] as [[String: Any]]) }
        let model = LessonGrammarPointsModel(lessonId: "7", service: LessonsService(client: grammarTestClient(harness)))
        await model.refresh()
        XCTAssertFalse(model.showsEntry, "无关联时，视图不创建标题和任何语法详情入口")
        XCTAssertTrue(model.points.isEmpty)
        XCTAssertNil(model.errorMessage, "成功返回空数组不属于加载失败")
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testRemovedLinksDisappearOnNextRefresh() async throws {
        // 模拟用户在 Web 删除关联后返回课文；不能残留此前可以点击的旧语法点。
        let script = GrammarResponseScript([
            try grammarJSON([grammarPointSummary()]), try grammarJSON([] as [[String: Any]])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = LessonGrammarPointsModel(lessonId: "7", service: LessonsService(client: grammarTestClient(harness)))
        await model.refresh()
        XCTAssertTrue(model.showsEntry)
        await model.refresh()
        XCTAssertFalse(model.showsEntry)
        XCTAssertTrue(model.points.isEmpty)
        XCTAssertNil(model.errorMessage)
    }

    func testFailureHidesStaleEntryAndRetryRecovers() async throws {
        let script = GrammarResponseScript([
            try grammarJSON([grammarPointSummary()]), MockHTTPResponse(statusCode: 503),
            try grammarJSON([grammarPointSummary("43")])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = LessonGrammarPointsModel(lessonId: "7", service: LessonsService(client: grammarTestClient(harness)))
        await model.refresh()
        XCTAssertTrue(model.showsEntry)
        await model.refresh()
        XCTAssertFalse(model.showsEntry)
        XCTAssertNotNil(model.errorMessage, "网络失败需要提供重试，不能冒充成功的空列表")
        XCTAssertFalse(model.isLoading)
        await model.refresh()
        XCTAssertTrue(model.showsEntry)
        XCTAssertEqual(model.points.map(\.id), ["43"])
        XCTAssertNil(model.errorMessage)
    }

    func testSlowLessonCannotPopulateAnotherLessonAndDuplicateLoadIsIgnored() async throws {
        let started = expectation(description: "第一篇课文的关联请求已经挂起")
        let script = GrammarResponseScript([
            MockHTTPResponse(keepsConnectionOpen: true), try grammarJSON([] as [[String: Any]]),
            try grammarJSON([grammarPointSummary()])
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let service = LessonsService(client: grammarTestClient(harness))
        let first = LessonGrammarPointsModel(lessonId: "7", service: service)
        let second = LessonGrammarPointsModel(lessonId: "8", service: service)
        let pending = Task { await first.refresh() }
        defer { pending.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(first.isLoading)
        XCTAssertFalse(first.showsEntry)
        await first.refresh()
        XCTAssertEqual(harness.requests.count, 1, "加载期间重复出现不再发同一请求")
        await second.refresh()
        XCTAssertFalse(second.showsEntry)
        pending.cancel()
        await pending.value
        XCTAssertFalse(first.showsEntry)
        XCTAssertNil(first.errorMessage, "取消不应显示加载错误")
        XCTAssertFalse(first.isLoading)
        await first.refresh()
        XCTAssertTrue(first.showsEntry, "取消后能够重新加载")
        XCTAssertFalse(second.showsEntry, "另一课文的关联结果不能串入本课")
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/lessons/7/grammar-points", "/api/v1/lessons/8/grammar-points",
            "/api/v1/lessons/7/grammar-points"
        ])
    }

    func testInvalidLessonIDsNeverReachNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法课文 ID 不得进入网络层")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = LessonsService(client: grammarTestClient(harness))
        for id in ["", "0", "-1", "../7", "7?x=1", "7/grammar-points", "７", "9223372036854775808"] {
            do {
                _ = try await service.grammarPoints(lessonId: id)
                XCTFail("应拒绝非法 ID：\(id)")
            } catch APIError.invalidRequest { } catch { XCTFail("错误类型不符：\(error)") }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testOldLessonSessionCannotReadLinksOrOpenDetailWithNewAccount() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧课文页不能使用新账号读取关联或详情")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = LessonsService(client: grammarTestClient(harness, context: context, store: store))
        let model = LessonGrammarPointsModel(lessonId: "7", service: service)
        await store.setToken("account-b")
        context.advance()
        await model.refresh()
        XCTAssertFalse(model.showsEntry)
        XCTAssertNil(model.errorMessage)
        // 特意在换账号后才取得子服务，确保它保留父服务的旧会话代次。
        do {
            _ = try await model.grammarService.point(id: "42")
            XCTFail("旧课文的详情子服务应取消请求")
        } catch is CancellationError { } catch { XCTFail("错误类型不符：\(error)") }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

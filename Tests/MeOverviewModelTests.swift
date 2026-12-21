import Foundation
import XCTest
@testable import EnglishLearning

/// 验证“我的”顶部学习概览只读模型：并发拉取既有统计与生词本计数接口、单接口容错及会话隔离。
@MainActor
final class MeOverviewModelTests: XCTestCase {
    func testRefreshLoadsOverviewAndFavoriteCountsConcurrently() async throws {
        let overviewResponse = try statisticsJSON(statisticsOverviewJSON())
        let countsResponse = try notebookCounts(18, mistaken: 4, paused: 2, mastered: 30)
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/statistics/overview":
                return overviewResponse
            case "/api/v1/me/words/counts":
                return countsResponse
            default:
                XCTFail("出现未预期的概览接口：\(request.url?.path ?? "")")
                return MockHTTPResponse(statusCode: 500)
            }
        }

        let model = MeOverviewModel(client: statisticsTestClient(harness))
        // 首次加载前不编造 0，全部展示占位破折号且隐藏连续天数胶囊。
        XCTAssertNil(model.streakDaysBadgeText)
        XCTAssertEqual(model.newWordsText, "—")
        XCTAssertEqual(model.dueWordsText, "—")
        XCTAssertEqual(model.favoriteWordsText, "—")

        await model.refresh()

        XCTAssertEqual(model.streakDaysBadgeText, "连续 9 天")
        XCTAssertEqual(model.newWordsText, "7 / 20")
        XCTAssertEqual(model.dueWordsText, "15")
        XCTAssertEqual(model.favoriteWordsText, "18")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)

        let paths = Set(harness.requests.compactMap { $0.url?.path })
        XCTAssertEqual(paths, Set(["/api/v1/statistics/overview", "/api/v1/me/words/counts"]))
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testPartialFailurePreservesAvailableValuesWithoutFabricatingZero() async throws {
        // 场景一：统计概览成功、生词本计数失败 -> 概览数值如实展示，已收藏保持“—”而非编造 0。
        let overviewResponse = try statisticsJSON(statisticsOverviewJSON())
        let harnessA = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/statistics/overview":
                return overviewResponse
            case "/api/v1/me/words/counts":
                return MockHTTPResponse(statusCode: 503)
            default:
                return MockHTTPResponse(statusCode: 500)
            }
        }
        let modelA = MeOverviewModel(client: statisticsTestClient(harnessA))
        await modelA.refresh()

        XCTAssertEqual(modelA.streakDaysBadgeText, "连续 9 天")
        XCTAssertEqual(modelA.newWordsText, "7 / 20")
        XCTAssertEqual(modelA.dueWordsText, "15")
        XCTAssertEqual(modelA.favoriteWordsText, "—", "计数接口失败时不能伪造已收藏为 0")
        XCTAssertNotNil(modelA.errorMessage)

        // 场景二：统计概览失败、生词本计数成功 -> 已收藏如实展示，统计指标保持“—”且不显示连续天数。
        let countsResponse = try notebookCounts(27)
        let harnessB = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/statistics/overview":
                return MockHTTPResponse(statusCode: 503)
            case "/api/v1/me/words/counts":
                return countsResponse
            default:
                return MockHTTPResponse(statusCode: 500)
            }
        }
        let modelB = MeOverviewModel(client: statisticsTestClient(harnessB))
        await modelB.refresh()

        XCTAssertNil(modelB.streakDaysBadgeText, "统计概览失败时不能伪造连续 0 天")
        XCTAssertEqual(modelB.newWordsText, "—")
        XCTAssertEqual(modelB.dueWordsText, "—")
        XCTAssertEqual(modelB.favoriteWordsText, "27")
        XCTAssertNotNil(modelB.errorMessage)
    }

    func testInvalidatedSessionCancelsSilentlyWithoutUsingNewToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "old-account-token")
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话的概览模型不应借用新账号 token 发出任何网络请求")
            return MockHTTPResponse(statusCode: 200)
        }
        let client = statisticsTestClient(harness, context: context, store: store)
        let model = MeOverviewModel(client: client)

        // 模拟退出登录并切换新账号：新 token 写入凭据库并推进会话代次。
        await store.setToken("new-account-token")
        context.advance()

        await model.refresh()

        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertNil(model.overview)
        XCTAssertNil(model.counts)
        XCTAssertNil(model.errorMessage, "会话失效导致的 CancellationError 应静默取消，不报网络失败")
        XCTAssertFalse(model.isLoading)
    }
}

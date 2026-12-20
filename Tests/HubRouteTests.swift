import Foundation
import XCTest
@testable import EnglishLearning

/// 测试生产视图实际使用的入口清单、目的地映射和弹层绑定，避免只检查显示文案。
/// 业务状态通过真实 StudyService → APIClient → URLProtocol 验证；这些单元测试不替代模拟器点击验收。
@MainActor
final class HubRouteTests: XCTestCase {
    func testPracticeAndWordsExposeEveryRequiredEntry() {
        XCTAssertEqual(LearningHub.practice.routes,
                       [.reading, .listening, .grammar, .speaking, .lessons, .chat, .matching, .history])
        XCTAssertEqual(LearningHub.words.title, "单词中心")
        XCTAssertEqual(LearningHub.words.routes,
                       [.flashcards, .dueReview, .spelling, .matching, .dictionary, .notebook, .wordbook])
        // 验证单词中心严格按原型分为“学习方式”与“词汇工具”两组（今日学习主按钮独立承载 flashcards）。
        XCTAssertEqual(LearningHub.words.sections.map(\.title), ["学习方式", "词汇工具"])
        XCTAssertEqual(LearningHub.words.sections.map(\.routes), [
            [.dueReview, .spelling, .matching],
            [.dictionary, .notebook, .wordbook]
        ])
        // 单词中心和其他入口统一称“生词本”，但仍需打开 Notebook，不能与旁边的词书入口混淆。
        XCTAssertEqual(HubRoute.notebook.title, "生词本")
        XCTAssertEqual(HubRoute.notebook.destination, .notebook)
        XCTAssertEqual(Set(LearningHub.allCases.flatMap(\.routes)), Set(HubRoute.allCases))
        for hub in LearningHub.allCases {
            XCTAssertEqual(Set(hub.routes.map(\.id)).count, hub.routes.count,
                           "同一 hub 的入口标识必须唯一，否则 SwiftUI 可能复用错误的卡片")
        }
    }

    func testEveryEntryResolvesToExistingFeatureOrHistoryPlaceholder() {
        let expected: [(HubRoute, HubDestination)] = [
            (.reading, .lessons), (.listening, .lessons), (.lessons, .lessons),
            (.grammar, .grammar), (.speaking, .speaking), (.chat, .chat),
            (.matching, .matching), (.history, .history),
            (.flashcards, .study(.all, .flashcard)),
            (.dueReview, .study(.due, .flashcard)),
            (.spelling, .study(.all, .spelling)),
            (.wordbook, .wordbook), (.notebook, .notebook), (.dictionary, .dictionary)
        ]
        XCTAssertEqual(expected.count, HubRoute.allCases.count)
        for (route, destination) in expected {
            XCTAssertEqual(route.destination, destination, "入口：\(route.rawValue)")
        }
    }

    func testOnlyExistingRootPagesSupplyTheirOwnNavigationStack() {
        // 词典复用无栈的 DictionaryLookupView；其他无栈页面由弹层提供导航，才能打开二级详情并返回。
        let existingStacks: Set<HubRoute> = [.reading, .listening, .lessons, .chat, .flashcards, .dueReview, .spelling]
        for route in HubRoute.allCases {
            XCTAssertEqual(route.destination.providesNavigationStack, existingStacks.contains(route),
                           "不能在已有 NavigationStack 外再嵌套一层：\(route.rawValue)")
        }
    }

    func testAllRoutesOpenAndReturnWithoutRequestsOrAutomaticScoring() throws {
        let harness = try NetworkTestHarness { request in
            XCTFail("纯路由不应自行发出请求：\(request)")
            return MockHTTPResponse(statusCode: 500)
        }
        let study = StudyModel(service: studyTestService(harness))
        let navigation = HubNavigation()
        for hub in LearningHub.allCases {
            for route in hub.routes {
                navigation.open(route, study: study)
                XCTAssertEqual(navigation.presentedRoute, route)
                navigation.dismiss()
                XCTAssertNil(navigation.presentedRoute, "关闭功能后应回到承载它的 hub")
                XCTAssertNil(navigation.studyNotice)
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testNonStudyRoutesAndReturnPreserveCurrentCardAndMode() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let study = StudyModel(service: studyTestService(harness))
        await study.loadIfNeeded()
        study.changeMode(.spelling)
        study.updateAnswer("尚未提交的输入")
        let requestCount = harness.requests.count
        let navigation = HubNavigation()

        for route in HubRoute.allCases where route != .flashcards && route != .dueReview && route != .spelling {
            navigation.open(route, study: study)
            navigation.dismiss()
            XCTAssertEqual(study.mode, .spelling)
            XCTAssertEqual(study.answer, "尚未提交的输入")
            XCTAssertEqual(study.currentCard?.wordId, "101")
            XCTAssertEqual(study.completedCount, 0)
        }
        XCTAssertEqual(harness.requests.count, requestCount)
    }

    func testSpellingRouteSelectsSpellingModeAndRespectsPendingReviewLock() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let study = StudyModel(service: studyTestService(harness))
        await study.loadIfNeeded()
        let navigation = HubNavigation()

        // 正常情况下从单词中心点击“拼写练习”，应直接切换为拼写模式且停留在今日学习范围。
        navigation.open(.spelling, study: study)
        XCTAssertEqual(study.mode, .spelling)
        XCTAssertEqual(study.scope, .all)
        XCTAssertNil(navigation.studyNotice)
        navigation.dismiss()

        // 存在待重试的闪卡提交时，拼写入口不得强行切换模式，必须保留原提交并提示用户。
        study.changeMode(.flashcard)
        server.reviewResponses = [MockHTTPResponse(statusCode: 503)]
        study.flip()
        await study.rate(.hard)
        XCTAssertTrue(study.hasPendingReview)

        navigation.open(.spelling, study: study)
        XCTAssertEqual(study.mode, .flashcard)
        XCTAssertNotNil(navigation.studyNotice, "存在待确认提交时不能切走模式，且应告知原因")
        navigation.dismiss()
    }

    func testFlashcardsSelectModeAndPreserveProgressOnReturnAndReentry() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let study = StudyModel(service: studyTestService(harness))
        await study.loadIfNeeded()
        study.flip()
        await study.rate(.good)
        study.changeMode(.spelling)
        let requestCount = harness.requests.count
        let navigation = HubNavigation()

        navigation.open(.flashcards, study: study)
        XCTAssertEqual(study.mode, .flashcard)
        XCTAssertEqual(study.scope, .all)
        XCTAssertNil(navigation.studyNotice)
        study.flip()
        navigation.dismiss()
        navigation.open(.flashcards, study: study)
        await study.loadIfNeeded()
        XCTAssertEqual(study.currentCard?.wordId, "102")
        XCTAssertEqual(study.completedCount, 1)
        XCTAssertTrue(study.isFlipped, "同范围返回再进入不能清空翻面状态")
        XCTAssertEqual(harness.requests.count, requestCount, "路由不得重新读取已就绪的学习队列")
        XCTAssertEqual(server.reviewBodies.count, 1, "返回与再进入不产生额外评分")
    }

    func testDueReviewChoosesDueEndpointBeforeDestinationLoads() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let study = StudyModel(service: studyTestService(harness))
        let navigation = HubNavigation()
        navigation.open(.dueReview, study: study)
        XCTAssertEqual(study.scope, .due)
        XCTAssertFalse(study.hasLoaded)
        await study.loadIfNeeded()
        XCTAssertEqual(study.currentCard?.wordId, "201")
        XCTAssertEqual(harness.requests.first?.url?.path, "/api/v1/study/due")
        XCTAssertFalse(harness.requests.contains { $0.url?.path == "/api/v1/study/queue" })
        let requestCount = harness.requests.count
        // 系统下拉关闭会直接写回 sheet 的可选绑定；再次打开必须与显式返回一样保留当前卡。
        navigation.presentedRoute = nil
        navigation.open(.dueReview, study: study)
        await study.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, requestCount)
        XCTAssertTrue(server.reviewBodies.isEmpty)
    }

    func testPendingReviewSurvivesDueEntryAndRetriesOriginalSubmission() async throws {
        let server = try StudyMockServer()
        server.reviewResponses = [MockHTTPResponse(statusCode: 503)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let study = StudyModel(service: studyTestService(harness))
        await study.loadIfNeeded()
        study.flip()
        await study.rate(.hard)
        XCTAssertTrue(study.hasPendingReview)
        let requestCount = harness.requests.count
        let navigation = HubNavigation()

        navigation.open(.dueReview, study: study)
        XCTAssertEqual(navigation.presentedRoute, .dueReview)
        XCTAssertNotNil(navigation.studyNotice, "无法切换范围时应解释为什么保留了原练习")
        XCTAssertEqual(study.scope, .all)
        XCTAssertEqual(study.currentCard?.wordId, "101")
        navigation.dismiss()
        XCTAssertTrue(study.hasPendingReview)
        XCTAssertEqual(harness.requests.count, requestCount)
        await study.retryReview()
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2)
        XCTAssertEqual(posts[0].value(forHTTPHeaderField: "Idempotency-Key"),
                       posts[1].value(forHTTPHeaderField: "Idempotency-Key"))
        XCTAssertEqual(study.completedCount, 1)
    }

    func testCheckedSpellingCannotBeDiscardedByFlashcardOrDueEntry() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let study = StudyModel(service: studyTestService(harness))
        await study.loadIfNeeded()
        study.changeMode(.spelling)
        study.updateAnswer("word-101")
        await study.checkSpelling()
        let requestCount = harness.requests.count
        let navigation = HubNavigation()

        for route in [HubRoute.flashcards, .dueReview] {
            navigation.open(route, study: study)
            XCTAssertNotNil(navigation.studyNotice)
            XCTAssertEqual(study.mode, .spelling)
            XCTAssertEqual(study.scope, .all)
            XCTAssertEqual(study.firstAnswer, "word-101")
            XCTAssertTrue(study.canSubmitSpelling)
            navigation.dismiss()
        }
        XCTAssertEqual(harness.requests.count, requestCount)
        XCTAssertTrue(server.spellingBodies.isEmpty)
    }

    func testTodaySummaryRefreshKeepsSharedStudyQueueUntouched() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let service = studyTestService(harness)
        let study = StudyModel(service: service)
        let today = TodayModel(service: service)
        await study.loadIfNeeded()
        study.flip()
        // 模拟从单词 hub 的工具返回后刷新摘要：第二次 queue 返回空页，但不能覆盖正式学习队列。
        await today.refresh()
        XCTAssertTrue(today.queue?.items.isEmpty == true)
        XCTAssertEqual(today.queue?.newWordsUsed, 2)
        XCTAssertEqual(today.queue?.dailyNewLimit, 20)
        XCTAssertEqual(today.dueCountText, "1")
        XCTAssertEqual(study.cards.map(\.wordId), ["101", "102"])
        XCTAssertTrue(study.isFlipped)
        XCTAssertEqual(study.completedCount, 0)
        XCTAssertTrue(server.reviewBodies.isEmpty)
    }
}

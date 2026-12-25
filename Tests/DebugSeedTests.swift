#if DEBUG
import Foundation
import XCTest
@testable import EnglishLearning

/// 调试种子模式自动化测试：
/// 验证启动参数解析零副作用、隔离运行时状态、全量业务 Service 经 DebugSeedURLProtocol 解码通过、
/// 音频 WAV 合法、聊天 SSE 长连接保活以及未知路径严格返回 404 不触网。
@MainActor
final class DebugSeedTests: XCTestCase {
    /// 构造一个绑定独立 SessionContext 与 DebugSeedURLProtocol 的离线 APIClient，避免干扰其他单测。
    private func makeSeedClient() -> (APIClient, URLSession) {
        let session = DebugSeedURLProtocol.makeSeedSession()
        let tokenStore = InMemoryTokenStore(token: DebugSeedLaunch.seedToken)
        let context = SessionContext()
        let client = APIClient(tokenStore: tokenStore, session: session, sessionContext: context)
        return (client, session)
    }

    func testLaunchParsingDefaultsAndAllRoutes() {
        // 普通启动参数（未传 --debug-seed）必须返回 nil，确保对正常 Debug 运行和测试零副作用。
        XCTAssertNil(DebugSeedLaunch.parse(arguments: ["EnglishLearning"]))
        XCTAssertNil(DebugSeedLaunch.parse(arguments: ["EnglishLearning", "--debug-route", "home"]))

        // 仅传 --debug-seed 未指定路由时，默认落到首页。
        XCTAssertEqual(
            DebugSeedLaunch.parse(arguments: ["EnglishLearning", "--debug-seed"]),
            DebugSeedLaunch(route: .home)
        )

        // 覆盖全部 35 个路由（含空格分隔和等号分隔两种写法）。
        XCTAssertEqual(DebugSeedRoute.allCases.count, 35)
        for route in DebugSeedRoute.allCases {
            XCTAssertEqual(
                DebugSeedLaunch.parse(arguments: ["EnglishLearning", "--debug-seed", "--debug-route", route.rawValue]),
                DebugSeedLaunch(route: route)
            )
            XCTAssertEqual(
                DebugSeedLaunch.parse(arguments: ["EnglishLearning", "--debug-seed", "--debug-route=\(route.rawValue)"]),
                DebugSeedLaunch(route: route)
            )
        }

        // 无法识别的路由名安全回退首页。
        XCTAssertEqual(
            DebugSeedLaunch.parse(arguments: ["EnglishLearning", "--debug-seed", "--debug-route", "unknown-page"]),
            DebugSeedLaunch(route: .home)
        )
    }

    func testRuntimeIsolationForSignedInAndLoginRoutes() async {
        // 已登录路由：应有假 token、2 篇本机历史（学习中在前、已完成在后），且外观跟随系统（preferredColorScheme == nil）。
        let signedInRuntime = DebugSeedRuntime(launch: DebugSeedLaunch(route: .home), sessionContext: SessionContext())
        defer { signedInRuntime.session.invalidateAndCancel() }
        XCTAssertNil(signedInRuntime.displayPreferences.preferredColorScheme)
        XCTAssertEqual(signedInRuntime.lessonHistory.entries.count, 2)
        XCTAssertEqual(signedInRuntime.lessonHistory.entries.first?.id, DebugSeedFixtures.primaryLessonID)
        XCTAssertEqual(signedInRuntime.lessonHistory.entries.first?.status, .learning)
        XCTAssertEqual(signedInRuntime.lessonHistory.entries.last?.status, .completed)
        await signedInRuntime.authSession.restore()
        XCTAssertEqual(signedInRuntime.authSession.phase, .signedIn)
        // restore 后本机阅读历史仍应保持 2 篇，不能被清空。
        XCTAssertEqual(signedInRuntime.lessonHistory.entries.count, 2)

        // 登录页路由：token 为 nil，恢复后停在 .signedOut。
        let loginRuntime = DebugSeedRuntime(launch: DebugSeedLaunch(route: .login), sessionContext: SessionContext())
        defer { loginRuntime.session.invalidateAndCancel() }
        await loginRuntime.authSession.restore()
        XCTAssertEqual(loginRuntime.authSession.phase, .signedOut)
        XCTAssertTrue(loginRuntime.lessonHistory.entries.isEmpty)
    }

    func testAllBusinessServicesDecodeSeedFixtures() async throws {
        let (client, session) = makeSeedClient()
        defer { session.invalidateAndCancel() }

        // 1. StudyService + TodayModel
        let studyService = StudyService(client: client)
        let queue = try await studyService.queue()
        XCTAssertFalse(queue.items.isEmpty)
        let due = try await studyService.due()
        XCTAssertFalse(due.items.isEmpty)
        let preview = try await studyService.preview(wordId: DebugSeedFixtures.primaryWordID)
        XCTAssertEqual(preview.wordId, DebugSeedFixtures.primaryWordID)
        XCTAssertEqual(preview.ratings.count, 4)
        let studyWord = try await studyService.word(wordId: DebugSeedFixtures.primaryWordID)
        XCTAssertEqual(studyWord.id, DebugSeedFixtures.primaryWordID)

        let todayModel = TodayModel(service: studyService)
        await todayModel.refresh()
        await todayModel.refreshStreak()
        XCTAssertNotNil(todayModel.queue)
        XCTAssertEqual(todayModel.streakDays, 18)

        // 2. LessonsService + LessonSpeakingService + DictationService
        let lessonsService = LessonsService(client: client)
        let coursesPage = try await lessonsService.courses(afterId: nil)
        XCTAssertEqual(coursesPage.items.count, 3)
        let lessonsPage = try await lessonsService.lessons(courseId: DebugSeedFixtures.primaryCourseID, afterId: nil)
        XCTAssertFalse(lessonsPage.items.isEmpty)
        let lessonDetail = try await lessonsService.lesson(id: DebugSeedFixtures.primaryLessonID)
        XCTAssertEqual(lessonDetail.sentences.count, 4)
        let lessonGrammar = try await lessonsService.grammarPoints(lessonId: DebugSeedFixtures.primaryLessonID)
        XCTAssertFalse(lessonGrammar.isEmpty)
        let media = try await lessonsService.media(lessonId: DebugSeedFixtures.primaryLessonID)
        XCTAssertEqual(media?.id, DebugSeedFixtures.primaryMediaID)

        // 校验离线下载的静音 WAV 具备合法 RIFF/WAVE 头且非空，测完删除临时文件。
        let mediaURL = try await lessonsService.downloadMedia(id: DebugSeedFixtures.primaryMediaID)
        defer { try? FileManager.default.removeItem(at: mediaURL) }
        let wavData = try Data(contentsOf: mediaURL)
        XCTAssertGreaterThan(wavData.count, 44)
        XCTAssertEqual(String(data: wavData.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wavData.subdata(in: 8..<12), encoding: .ascii), "WAVE")

        let speakingCaps = try await lessonsService.speakingService.capabilities()
        XCTAssertTrue(speakingCaps.transcriptionAvailable)
        let recordings = try await lessonsService.speakingService.recordings(lessonId: DebugSeedFixtures.primaryLessonID)
        XCTAssertFalse(recordings.isEmpty)

        let dictationHistory = try await lessonsService.dictationService.history(lessonId: DebugSeedFixtures.primaryLessonID)
        XCTAssertFalse(dictationHistory.isEmpty)
        let dictationSummary = try await lessonsService.dictationService.summary()
        XCTAssertGreaterThan(dictationSummary.firstAttempts, 0)

        // 3. DictionaryService + ExamplesService + NotebookService + WordbookService
        let dictionaryService = DictionaryService(client: client)
        let searchResults = try await dictionaryService.search(query: "resilient")
        XCTAssertFalse(searchResults.isEmpty)
        // 验证查词路由默认前缀 "res" 可稳定命中至少 5 条高频词条，使结果区密度充实。
        let prefixSearchResults = try await dictionaryService.search(query: "res")
        XCTAssertGreaterThanOrEqual(prefixSearchResults.count, 5)
        XCTAssertTrue(prefixSearchResults.map(\.word).contains("resilient"))
        XCTAssertTrue(prefixSearchResults.map(\.word).contains("resolve"))
        let tags = try await dictionaryService.tags()
        XCTAssertFalse(tags.items.isEmpty)
        let browsePage = try await dictionaryService.browse(tag: nil, afterId: "0")
        XCTAssertFalse(browsePage.items.isEmpty)
        let wordDetail = try await dictionaryService.word(id: DebugSeedFixtures.primaryWordID)
        XCTAssertEqual(wordDetail.word, "resilient")

        let examplesService = ExamplesService(client: client)
        let examplesCap = try await examplesService.capability()
        XCTAssertTrue(examplesCap.canGenerate)
        let examplesResp = try await examplesService.generate(target: .word(id: DebugSeedFixtures.primaryWordID))
        XCTAssertFalse(examplesResp.examples.isEmpty)

        let notebookService = NotebookService(client: client)
        let favoritePage = try await notebookService.words(filter: .favorite)
        XCTAssertEqual(favoritePage.items.count, 8)
        let mistakenPage = try await notebookService.words(filter: .mistaken)
        XCTAssertFalse(mistakenPage.items.isEmpty)
        let masteredPage = try await notebookService.words(filter: .mastered)
        XCTAssertFalse(masteredPage.items.isEmpty)
        let notebookCounts = try await notebookService.counts()
        XCTAssertEqual(notebookCounts.favorite, 8)

        let wordbookService = WordbookService(client: client)
        let books = try await wordbookService.books()
        XCTAssertEqual(books.count, 3)
        let bookWords = try await wordbookService.words(bookId: DebugSeedFixtures.primaryWordbookID, afterId: nil, tag: nil)
        XCTAssertFalse(bookWords.items.isEmpty)

        // 4. ChatService
        let chatService = ChatService(client: client)
        let conversations = try await chatService.conversations()
        XCTAssertFalse(conversations.isEmpty)
        let chatCaps = try await chatService.capabilities()
        XCTAssertTrue(chatCaps.configured)
        let scenarios = try await chatService.scenarios()
        XCTAssertFalse(scenarios.isEmpty)
        let conversationDetail = try await chatService.conversation(id: DebugSeedFixtures.primaryConversationID)
        XCTAssertEqual(conversationDetail.turns.count, 2)

        // 5. GrammarService + SpeakingTasksService + MatchingService
        let grammarService = GrammarService(client: client)
        let grammarPoints = try await grammarService.points()
        XCTAssertFalse(grammarPoints.isEmpty)
        let grammarDetail = try await grammarService.point(id: DebugSeedFixtures.primaryGrammarPointID)
        XCTAssertEqual(grammarDetail.exercises.count, 2)
        let grammarSummary = try await grammarService.summary()
        XCTAssertFalse(grammarSummary.isEmpty)

        let speakingTasksService = SpeakingTasksService(client: client)
        let speakingTasks = try await speakingTasksService.tasks()
        XCTAssertFalse(speakingTasks.isEmpty)
        let speakingCompletions = try await speakingTasksService.completions()
        XCTAssertFalse(speakingCompletions.isEmpty)

        let matchingService = MatchingService(client: client)
        let matchingRound = try await matchingService.round(source: .today, count: 10)
        XCTAssertEqual(matchingRound.items.count, 10)
        XCTAssertEqual(matchingRound.requestedCount, 10)

        // 6. StatisticsService + SettingsService + TTSService
        let statisticsService = StatisticsService(client: client)
        let overview = try await statisticsService.overview()
        XCTAssertEqual(overview.streakDays, 18)
        let forecast = try await statisticsService.reviewForecast()
        XCTAssertEqual(forecast.days.count, 7)

        let settingsService = SettingsService(client: client)
        let user = try await settingsService.currentUser()
        XCTAssertEqual(user.username, "demo")

        let ttsService = TTSService(client: client)
        let ttsConfigured = try await ttsService.status()
        XCTAssertTrue(ttsConfigured)
    }

    func testChatEventsSSEEmitsReadyAndStaysOpenUntilCancelled() async throws {
        let (client, session) = makeSeedClient()
        defer { session.invalidateAndCancel() }

        let chatService = ChatService(client: client)
        let connection = try chatService.events(
            conversationID: DebugSeedFixtures.primaryConversationID,
            lastSeq: nil,
            clientID: UUID()
        )
        defer { connection.cancel() }

        var iterator = connection.events.makeAsyncIterator()
        // XCTUnwrap 的第一个参数是同步自动闭包（@autoclosure），不支持直接写 await；
        // 因此先把异步迭代器的首条结果取到临时常量，再交给 XCTUnwrap 做非空校验与解包。
        let firstEvent = await iterator.next()
        let firstResult = try XCTUnwrap(firstEvent)
        let sseEvent = try firstResult.get()
        let parsed = try ChatConversationEvent.parse(sseEvent)
        if case .ready(let seq, let reset) = parsed {
            XCTAssertEqual(seq, 1)
            XCTAssertTrue(reset)
        } else {
            XCTFail("期望收到 ready 事件，实际收到：\(parsed)")
        }

        // 取消连接后流应能正常终止，不挂起。
        connection.cancel()
        let nextResult = await iterator.next()
        XCTAssertNil(nextResult)
    }

    func testUnmatchedRouteReturns404WithoutTouchingRealNetwork() async {
        let (client, session) = makeSeedClient()
        defer { session.invalidateAndCancel() }

        struct EmptyBody: Decodable {}
        do {
            let _: EmptyBody = try await client.send(path: "api/v1/does-not-exist")
            XCTFail("未注册路径应返回 404，不能成功")
        } catch APIError.http(let status, _, _) {
            XCTAssertEqual(status, 404)
        } catch {
            XCTFail("未注册路径应返回 HTTP 404，实际错误：\(error)")
        }
    }
}
#endif

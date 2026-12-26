import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实 APIClient → URLProtocol 链路核对 URL、游标和 DTO，不访问真实后端。
@MainActor
final class LessonsPaginationTests: XCTestCase {
    func testCoursesFollowServerCursorDeduplicateAndStopAtNull() async throws {
        let harness = try NetworkTestHarness { request in
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "50")
            XCTAssertEqual(request.url?.path, "/api/v1/courses")
            if query.contains(where: { $0.name == "afterId" }) {
                XCTAssertEqual(query.first { $0.name == "afterId" }?.value, "51")
                return lessonJSONResponse(#"{"items":[{"id":"2","title":"重叠行","description":""},{"id":"52","title":"第二页","description":""}],"nextAfterId":null}"#)
            }
            return lessonJSONResponse(#"{"items":[{"id":"1","title":"第一课","description":"说明"},{"id":"2","title":"第二课","description":""}],"nextAfterId":"51"}"#)
        }
        let service = lessonsTestService(harness)
        let model = CursorListModel(failureMessage: "读取失败", fetch: service.courses)
        await model.loadIfNeeded()
        XCTAssertEqual(model.nextAfterId, "51", "必须传递服务端游标，不能用最后一行的 ID 代替")
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ["1", "2", "52"])
        XCTAssertNil(model.nextAfterId)
        XCTAssertEqual(harness.requests.count, 2)
        XCTAssertEqual(harness.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer lessons-test-token")
    }

    func testLessonDirectoryUsesSameCursorAndRefreshRestartsAtFirstPage() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/courses/7/lessons")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(query.first { $0.name == "limit" }?.value, "50")
            let cursor = query.first { $0.name == "afterId" }?.value
            XCTAssertTrue(cursor == nil || cursor == "19")
            return lessonJSONResponse(cursor == nil
                ? #"{"items":[{"id":"10","courseId":"7","title":"课文一","currentVersion":2,"updatedAt":"2026-12-06T12:00:00Z"}],"nextAfterId":"19"}"#
                : #"{"items":[{"id":"20","courseId":"7","title":"课文二","currentVersion":3,"updatedAt":"2026-12-06T12:00:00.123Z"}],"nextAfterId":null}"#)
        }
        let service = lessonsTestService(harness)
        let model = CursorListModel<LessonSummary>(failureMessage: "读取失败") {
            try await service.lessons(courseId: "7", afterId: $0)
        }
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ["10", "20"])
        XCTAssertEqual(model.items.last?.currentVersion, 3)
        XCTAssertEqual(model.items.last?.updatedAt, "2026-12-06T12:00:00.123Z")
        await model.refresh()
        XCTAssertEqual(model.items.map(\.id), ["10"])
        XCTAssertEqual(model.nextAfterId, "19")
        XCTAssertNil(URLComponents(url: try XCTUnwrap(harness.requests.last?.url),
                                  resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "afterId" })
    }

    func testEmptyPageAndRepeatedCursorDoNotLoop() async {
        var calls = 0
        let model = CursorListModel<LessonCourse>(failureMessage: "读取失败") { cursor in
            calls += 1
            return ContentPage(items: [], nextAfterId: cursor == nil ? "8" : cursor)
        }
        await model.refresh()
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(model.hasLoaded)
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(calls, 2)
        XCTAssertNil(model.nextAfterId)
    }

    func testAppendFailureRetainsCursorAndExplicitRetryLoadsSamePage() async throws {
        var cursors: [String?] = []
        let model = CursorListModel<LessonCourse>(failureMessage: "读取失败") { cursor in
            cursors.append(cursor)
            if cursors.count == 2 { throw URLError(.notConnectedToInternet) }
            return ContentPage(items: [LessonCourse(id: cursor ?? "1", title: "课程", description: "")],
                               nextAfterId: cursor == nil ? "9" : nil)
        }
        await model.refresh()
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ["1"])
        XCTAssertEqual(model.nextAfterId, "9")
        XCTAssertNotNil(model.errorMessage)
        await model.loadMore()
        XCTAssertEqual(cursors.count, 2, "失败后不得因底部行反复出现而自动重试")
        await model.retry()
        XCTAssertEqual(cursors, [nil, "9", "9"])
        XCTAssertEqual(model.items.map(\.id), ["1", "9"])
        XCTAssertNil(model.errorMessage)
    }

    func testRefreshFailureRetainsRowsAndRetryStillStartsAtFirstPage() async {
        var cursors: [String?] = []
        let model = CursorListModel<LessonCourse>(failureMessage: "读取失败") { cursor in
            cursors.append(cursor)
            if cursors.count == 2 { throw URLError(.timedOut) }
            return ContentPage(items: [LessonCourse(id: "1", title: "课程", description: "")], nextAfterId: "9")
        }
        await model.refresh()
        await model.refresh()
        XCTAssertEqual(model.items.count, 1)
        XCTAssertNotNil(model.errorMessage)
        await model.retry()
        XCTAssertEqual(cursors, [nil, nil, nil])
        XCTAssertNil(model.errorMessage)
    }

    func testRefreshDiscardsLateAppendAndBlocksDuplicateLoadMore() async {
        let started = expectation(description: "追加请求已挂起")
        var continuation: CheckedContinuation<ContentPage<LessonCourse>, Never>?
        var firstPageCalls = 0
        var appendCalls = 0
        let model = CursorListModel<LessonCourse>(failureMessage: "读取失败") { cursor in
            if cursor != nil {
                appendCalls += 1
                return await withCheckedContinuation {
                    continuation = $0
                    started.fulfill()
                }
            }
            firstPageCalls += 1
            return ContentPage(items: [LessonCourse(id: String(firstPageCalls), title: "课程", description: "")],
                               nextAfterId: "9")
        }
        await model.refresh()
        let append = Task { await model.loadMore() }
        await fulfillment(of: [started], timeout: 2)
        await model.loadMore()
        XCTAssertEqual(appendCalls, 1)
        await model.refresh()
        continuation?.resume(returning: ContentPage(
            items: [LessonCourse(id: "99", title: "过期页", description: "")], nextAfterId: nil
        ))
        await append.value
        XCTAssertEqual(model.items.map(\.id), ["2"])
        XCTAssertEqual(model.nextAfterId, "9")
        XCTAssertFalse(model.isLoading)
    }

    func testCancelledFirstLoadCanBeRetriedWithoutError() async {
        var calls = 0
        let model = CursorListModel<LessonCourse>(failureMessage: "读取失败") { _ in
            calls += 1
            if calls == 1 { throw CancellationError() }
            return ContentPage(items: [], nextAfterId: nil)
        }
        await model.loadIfNeeded()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        await model.loadIfNeeded()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(calls, 2)
    }
}

@MainActor
final class LessonContractTests: XCTestCase {
    func testCatalogCompletionFieldsDecodeNewMissingAndNullValues() throws {
        // 新字段兼容旧响应和 null，但不能静默吞掉错误类型，以免显示虚假的完成数据。
        for fields in ["", #", "lessonCount":null, "completedCount":null"#,
                       #", "lessonCount":4, "completedCount":4"#] {
            let json = #"{"id":"7","title":"课程","description":""\#(fields)}"#
            let course = try JSONDecoder().decode(LessonCourse.self, from: Data(json.utf8))
            XCTAssertEqual(course.lessonCount, fields.contains(":4") ? 4 : 0)
            XCTAssertEqual(course.completedCount, course.lessonCount)
            XCTAssertEqual(course.isCompleted, course.lessonCount > 0)
        }
        for fields in ["", #", "completed":null"#, #", "completed":false"#, #", "completed":true"#] {
            let json = #"{"id":"10","courseId":"7","title":"课文","currentVersion":2,"updatedAt":"now"\#(fields)}"#
            let lesson = try JSONDecoder().decode(LessonSummary.self, from: Data(json.utf8))
            XCTAssertEqual(lesson.completed, fields.contains("true"))
        }
        let malformed = #"{"id":"7","title":"课程","description":"","lessonCount":"4"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(LessonCourse.self, from: Data(malformed.utf8)))
        let malformedLesson = #"{"id":"10","courseId":"7","title":"课文","currentVersion":1,"updatedAt":"now","completed":"true"}"#
        XCTAssertThrowsError(try JSONDecoder().decode(LessonSummary.self, from: Data(malformedLesson.utf8)))
    }

    func testCatalogServicePreservesServerCompletionFields() async throws {
        let harness = try NetworkTestHarness { request in
            // 覆盖正式 service 的解码路径，防止 DTO 单测通过但网络层遗漏字段。
            if request.url?.path == "/api/v1/courses" {
                return lessonJSONResponse(#"{"items":[{"id":"7","title":"课程","description":"","lessonCount":3,"completedCount":2}],"nextAfterId":null}"#)
            }
            XCTAssertEqual(request.url?.path, "/api/v1/courses/7/lessons")
            return lessonJSONResponse(#"{"items":[{"id":"10","courseId":"7","title":"课文","currentVersion":2,"updatedAt":"now","completed":true}],"nextAfterId":null}"#)
        }
        let service = lessonsTestService(harness)
        let courses = try await service.courses(afterId: nil)
        let lessons = try await service.lessons(courseId: "7", afterId: nil)
        XCTAssertEqual(courses.items.first?.lessonCount, 3)
        XCTAssertEqual(courses.items.first?.completedCount, 2)
        XCTAssertEqual(courses.items.first?.isCompleted, false)
        XCTAssertEqual(lessons.items.first?.completed, true)
    }

    func testLessonDecodingAndMatchingVersionRestore() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/lessons/10")
            return lessonJSONResponse(lessonFixture)
        }
        let lesson = try await lessonsTestService(harness).lesson(id: "10")
        XCTAssertEqual(lesson.title, "A day")
        XCTAssertEqual(lesson.sentences.map(\.text), ["Hello.", "Good morning.", "No timing."])
        XCTAssertEqual(lesson.sentences[1].translation, "早上好。")
        XCTAssertNil(lesson.sentences[2].startMs)
        XCTAssertEqual(lesson.restoredProgress, LessonProgress(
            contentVersion: 3, sentenceIndex: 1, positionMs: 1_500, completed: true
        ))
    }

    func testOldVersionDiscardsSentencePositionAndCompletedTogether() throws {
        let data = Data(lessonFixture.replacingOccurrences(of: "\"contentVersion\":3", with: "\"contentVersion\":2").utf8)
        let lesson = try JSONDecoder().decode(LessonDetail.self, from: data)
        XCTAssertEqual(lesson.restoredProgress, LessonProgress(
            contentVersion: 3, sentenceIndex: 0, positionMs: 0, completed: false
        ))
    }

    func testInvalidIndexAndMissingProgressRestoreFromBeginning() throws {
        let invalid = lessonFixture.replacingOccurrences(of: "\"sentenceIndex\":1", with: "\"sentenceIndex\":99")
        let lesson = try JSONDecoder().decode(LessonDetail.self, from: Data(invalid.utf8))
        XCTAssertEqual(lesson.restoredProgress.sentenceIndex, 0)
        XCTAssertEqual(lesson.restoredProgress.positionMs, 0)
        let withoutProgress = LessonDetail(id: "10", courseId: "7", title: "空课文", version: 1,
                                           sentences: [], progress: nil)
        XCTAssertEqual(withoutProgress.restoredProgress.positionMs, 0)
    }

    func testNoMediaSupports204AndJSONNull() async throws {
        for response in [MockHTTPResponse(statusCode: 204), lessonJSONResponse("null")] {
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.url?.path, "/api/v1/lessons/10/media")
                return response
            }
            let media = try await lessonsTestService(harness).media(lessonId: "10")
            XCTAssertNil(media)
        }
    }

    func testMediaMetadataDecodesAndHTTPFailureIsNotTreatedAsNoMedia() async throws {
        let harness = try NetworkTestHarness { _ in
            lessonJSONResponse(#"{"id":"99","lessonId":"10","originalName":"lesson.mp3","contentType":"audio/mpeg","sizeBytes":1234,"sha256":"deadbeef","contentUrl":"https://ignored.invalid/file"}"#)
        }
        let media = try await lessonsTestService(harness).media(lessonId: "10")
        XCTAssertEqual(media?.id, "99")
        XCTAssertEqual(media?.contentType, "audio/mpeg")
        XCTAssertEqual(media?.sizeBytes, 1_234)
        XCTAssertEqual(media?.sha256, "deadbeef")

        // 兼容旧版响应未携带 sizeBytes / sha256 字段时正常解码为 nil。
        let legacyHarness = try NetworkTestHarness { _ in
            lessonJSONResponse(#"{"id":"99","lessonId":"10","originalName":"lesson.mp3","contentType":"audio/mpeg"}"#)
        }
        let legacyMedia = try await lessonsTestService(legacyHarness).media(lessonId: "10")
        XCTAssertEqual(legacyMedia?.id, "99")
        XCTAssertNil(legacyMedia?.sizeBytes)
        XCTAssertNil(legacyMedia?.sha256)

        for status in [401, 404, 500] {
            let failed = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: status) }
            do {
                _ = try await lessonsTestService(failed).media(lessonId: "10")
                XCTFail("媒体查询错误必须交给重试状态")
            } catch APIError.http(let actual, _, _) {
                XCTAssertEqual(actual, status)
            }
        }
    }

    func testSessionCachesCompleteDirectoryAndCapabilitiesWithinSameLogin() async throws {
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/courses/7/lessons":
                return lessonJSONResponse(#"{"items":[{"id":"10","courseId":"7","title":"课文一","currentVersion":1,"updatedAt":"2026-12-06T12:00:00Z"},{"id":"11","courseId":"7","title":"课文二","currentVersion":1,"updatedAt":"2026-12-06T12:00:00Z"}],"nextAfterId":null}"#)
            case "/api/v1/speaking/capabilities":
                return lessonJSONResponse(#"{"transcriptionAvailable":true,"maxRecordingBytes":1048576,"maxDurationMs":60000,"scoringMethod":"asr","scoreNotice":""}"#)
            case "/api/v1/ai/capabilities":
                return lessonJSONResponse(#"{"configured":true,"examplesAvailable":true,"message":""}"#)
            default:
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let service = lessonsTestService(harness)

        // 1. 列表页完整加载一页目录后，同会话 LessonNavigationModel 直接命中缓存，不重复发目录请求。
        _ = try await service.lessons(courseId: "7", afterId: nil)
        let nav = LessonNavigationModel(lessonId: "10", courseId: "7", service: service)
        await nav.load()
        XCTAssertEqual(nav.lessons.map(\.id), ["10", "11"])
        XCTAssertEqual(nav.next?.id, "11")
        XCTAssertEqual(harness.requests.filter { $0.url?.path == "/api/v1/courses/7/lessons" }.count, 1)

        // 2. 同登录会话内，已确认可用的跟读和 AI 例句能力结果应被复用；新建会话服务则重新查询。
        _ = try await service.speakingService.capabilities()
        _ = try await service.speakingService.capabilities()
        _ = try await service.examplesService.capability()
        _ = try await service.examplesService.capability()
        XCTAssertEqual(harness.requests.filter { $0.url?.path == "/api/v1/speaking/capabilities" }.count, 1)
        XCTAssertEqual(harness.requests.filter { $0.url?.path == "/api/v1/ai/capabilities" }.count, 1)

        let nextSessionService = lessonsTestService(harness)
        _ = try await nextSessionService.speakingService.capabilities()
        _ = try await nextSessionService.examplesService.capability()
        XCTAssertEqual(harness.requests.filter { $0.url?.path == "/api/v1/speaking/capabilities" }.count, 2)
        XCTAssertEqual(harness.requests.filter { $0.url?.path == "/api/v1/ai/capabilities" }.count, 2)
    }

    func testMediaDownloadUsesMediaIDBearerAndTemporaryFile() async throws {
        let bytes = Data([0x49, 0x44, 0x33, 0x00])
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/media/99/content")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer lessons-test-token")
            XCTAssertNil(request.url?.query, "token 不得出现在可记录的 URL 中")
            return MockHTTPResponse(headers: ["Content-Type": "audio/mpeg"], chunks: [bytes])
        }
        let fileURL = try await lessonsTestService(harness).downloadMedia(id: "99")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        XCTAssertTrue(fileURL.isFileURL)
        XCTAssertEqual(try Data(contentsOf: fileURL), bytes)
        XCTAssertFalse(fileURL.pathExtension.isEmpty)
    }

    func testSaveProgressSendsOnlyFourCamelCaseFieldsAndAccepts204() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/me/lessons/10/progress")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer lessons-test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["contentVersion", "sentenceIndex", "positionMs", "completed"])
            XCTAssertEqual(body["contentVersion"] as? Int, 3)
            XCTAssertEqual(body["sentenceIndex"] as? Int, 1)
            XCTAssertEqual(body["positionMs"] as? Int, 1_500)
            XCTAssertEqual(body["completed"] as? Bool, false)
            return MockHTTPResponse(statusCode: 204)
        }
        try await lessonsTestService(harness).saveProgress(lessonId: "10", progress: LessonProgress(
            contentVersion: 3, sentenceIndex: 1, positionMs: 1_500, completed: false
        ))
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testSaveAcceptsProgressResponseWithExtraUpdatedAt() async throws {
        let harness = try NetworkTestHarness { _ in
            lessonJSONResponse(#"{"contentVersion":3,"sentenceIndex":1,"positionMs":1500,"completed":false,"updatedAt":"2026-12-06T12:00:00Z"}"#)
        }
        try await lessonsTestService(harness).saveProgress(lessonId: "10", progress: LessonProgress(
            contentVersion: 3, sentenceIndex: 1, positionMs: 1_500, completed: false
        ))
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testSaveRejectsResponseThatDidNotPersistRequestedCompletionTarget() async throws {
        let harness = try NetworkTestHarness { _ in
            lessonJSONResponse(#"{"contentVersion":3,"sentenceIndex":1,"positionMs":1500,"completed":true,"updatedAt":"2026-12-06T12:00:00Z"}"#)
        }
        let service = lessonsTestService(harness)
        do {
            try await service.saveProgress(lessonId: "10", progress: LessonProgress(
                contentVersion: 3, sentenceIndex: 1, positionMs: 1_500, completed: false
            ))
            XCTFail("撤销请求不能把服务端仍为已完成的响应当作成功")
        } catch APIError.invalidResponse {
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testSessionChangePreventsDelayedSaveFromUsingNewAccount() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话不得发送请求")
            return MockHTTPResponse(statusCode: 204)
        }
        let service = lessonsTestService(harness, context: context)
        context.advance()
        do {
            try await service.saveProgress(lessonId: "10", progress: LessonProgress(
                contentVersion: 1, sentenceIndex: 0, positionMs: 0, completed: false
            ))
            XCTFail("应取消旧会话的保存")
        } catch is CancellationError {
            XCTAssertTrue(harness.requests.isEmpty)
        }
    }

    func testInvalidPathIDNeverReachesNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法 ID 不应请求服务器")
            return MockHTTPResponse(statusCode: 200)
        }
        let service = lessonsTestService(harness)
        for id in ["../1", "0", "-1", "9223372036854775808", "1?other=2"] {
            do {
                _ = try await service.lesson(id: id)
                XCTFail("应拒绝非法 ID：\(id)")
            } catch APIError.invalidRequest { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

final class LessonTimelineTests: XCTestCase {
    func testHalfOpenIntervalsGapsAndMissingTimestamps() throws {
        let lesson = try JSONDecoder().decode(LessonDetail.self, from: Data(lessonFixture.utf8))
        let cases: [(Int, Int?)] = [(-1, nil), (0, 0), (999, 0), (1_000, 1), (1_999, 1), (2_000, nil), (8_000, nil)]
        for (position, index) in cases {
            XCTAssertEqual(LessonTimeline.sentenceIndex(at: position, sentences: lesson.sentences), index)
        }
        let gaps = [timedSentence(100, 200), timedSentence(300, 400)]
        XCTAssertNil(LessonTimeline.sentenceIndex(at: 250, sentences: gaps))
        XCTAssertNil(LessonTimeline.sentenceIndex(at: 0, sentences: []))
    }

    func testOverlapsUseDocumentOrderAndInvalidIntervalsAreIgnored() {
        let overlapping = [timedSentence(100, 400), timedSentence(0, 300)]
        XCTAssertEqual(LessonTimeline.sentenceIndex(at: 200, sentences: overlapping), 0)
        XCTAssertEqual(LessonTimeline.sentenceIndex(at: 50, sentences: overlapping), 1)
        let invalid = [timedSentence(nil, 200), timedSentence(100, nil), timedSentence(300, 300),
                       timedSentence(-1, 100), timedSentence(0, 86_400_001)]
        XCTAssertNil(LessonTimeline.sentenceIndex(at: 50, sentences: invalid))
    }

    func testTimeTextUsesWebRoundingAndHourFormat() {
        XCTAssertEqual(LessonTimeline.timeText(milliseconds: -1), "0:00")
        XCTAssertEqual(LessonTimeline.timeText(milliseconds: 59_999), "0:59")
        XCTAssertEqual(LessonTimeline.timeText(milliseconds: 60_000), "1:00")
        XCTAssertEqual(LessonTimeline.timeText(milliseconds: 3_661_999), "1:01:01")
    }

    private func timedSentence(_ start: Int?, _ end: Int?) -> LessonSentence {
        LessonSentence(text: "Text", translation: "译文", startMs: start, endMs: end)
    }
}

/// 后端允许附加元数据；夹具故意带 updatedAt/annotations/source，验证读取不依赖未实现功能。
private let lessonFixture = #"{"id":"10","courseId":"7","title":"A day","version":3,"sentences":[{"text":"Hello.","translation":"你好。","startMs":0,"endMs":1000},{"text":"Good morning.","translation":"早上好。","startMs":1000,"endMs":2000,"alignmentConfidence":0.9},{"text":"No timing.","translation":"","startMs":null,"endMs":null}],"progress":{"contentVersion":3,"sentenceIndex":1,"positionMs":1500,"completed":true,"updatedAt":"2026-12-06T12:00:00Z"},"annotations":[],"source":"MANUAL","autoGenerated":false}"#

private func lessonJSONResponse(_ json: String) -> MockHTTPResponse {
    MockHTTPResponse(chunks: [Data(json.utf8)])
}

/// 正式服务自己带 /api/v1；移除通用 harness 的前缀，才能检测是否错误地重复了 API 路径。
@MainActor
func lessonsTestService(_ harness: NetworkTestHarness, context: SessionContext = SessionContext()) -> LessonsService {
    LessonsService(client: APIClient(
        tokenStore: InMemoryTokenStore(token: "lessons-test-token"), session: harness.session,
        baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
        notificationCenter: NotificationCenter(), sessionContext: context
    ))
}

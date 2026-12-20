import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实服务和 URLSession 请求桩，验证首页预览不会变成一次阅读器打开操作。
@MainActor
final class HomeLessonModelTests: XCTestCase {
    func testFindsCourseBeyondFirstThreeAndUsesDeduplicatedPaginatedLessonNumber() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let cursor = query.first { $0.name == "afterId" }?.value
            switch request.url?.path {
            case "/api/v1/lessons/20": return try homeLessonResponse()
            case "/api/v1/courses":
                XCTAssertEqual(query.first { $0.name == "limit" }?.value, "50")
                if cursor == nil {
                    return try homePageResponse((1...3).map {
                        ["id": String($0), "title": "课程\($0)", "description": ""]
                    }, next: "3")
                }
                XCTAssertEqual(cursor, "3")
                return try homePageResponse([
                    ["id": "3", "title": "重叠课程", "description": ""],
                    ["id": "7", "title": "第四门课程", "description": ""]
                ])
            case "/api/v1/courses/7/lessons":
                if cursor == nil { return try homeDirectoryResponse(["90"], next: "123") }
                XCTAssertEqual(cursor, "123")
                // ID 无序且跨页重叠，目标应是第 2 课，不能变成第 3 课或按 ID 排序。
                return try homeDirectoryResponse(["90", "20", "800"])
            default:
                XCTFail("首页出现额外请求：\(request.url?.path ?? "")")
                return MockHTTPResponse(statusCode: 500)
            }
        }
        let model = HomeLessonModel(service: lessonsTestService(harness))
        await model.refresh(try homeHistoryEntry())
        XCTAssertEqual(model.detail?.id, "20")
        XCTAssertEqual(model.courseTitle, "第四门课程")
        XCTAssertEqual(model.lessonNumber, 2)
        XCTAssertEqual(model.percent, 67)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 5)
    }

    func testLoadedCourseListAvoidsCourseRequestsAndPreviewDoesNotWriteHistoryOrActivateReader() async throws {
        let suite = "HomeLessonModelTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = LessonHistoryStore(defaults: defaults)
        history.activate(username: "reader", token: "token")
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/lessons/20" { return try homeLessonResponse() }
            if request.url?.path == "/api/v1/lessons/90" { return try homeLessonResponse(id: "90") }
            if request.url?.path == "/api/v1/courses/7/lessons" { return try homeDirectoryResponse(["90", "20"]) }
            if request.url?.path == "/api/v1/lessons/90/media" { return MockHTTPResponse(statusCode: 204) }
            XCTFail("预览不应查询媒体、重复加载课程或产生进度写入")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = LessonsService(client: statisticsTestClient(harness), history: history)
        let reader = LessonModel(lessonId: "90", service: service)
        await reader.activate()
        let previousHistory = history.entries
        let previousCount = harness.requests.count
        let model = HomeLessonModel(service: service)
        // 第四门也必须保留在传入列表里，不能先 prefix(3) 再交给预览模型。
        let courses = (1...3).map { LessonCourse(id: String($0), title: "其他课程", description: "") }
            + [LessonCourse(id: "7", title: "已加载课程", description: "")]
        await model.refresh(try homeHistoryEntry(), courses: courses)
        XCTAssertEqual(model.courseTitle, "已加载课程")
        XCTAssertEqual(model.lessonNumber, 2)
        XCTAssertEqual(history.entries, previousHistory, "预览不能重排或更新历史记录")
        XCTAssertTrue(reader.isActive, "预览不能抢占已存在的阅读器")
        XCTAssertEqual(harness.requests.count - previousCount, 2)
        XCTAssertTrue(harness.requests.allSatisfy { $0.httpMethod == "GET" })
        // 未操作阅读器，不调用会安排保存的离页方法；本测试只验证预览的只读边界。
    }

    func testPendingProgressIsFlushedBeforeReadingDetail() async throws {
        let progress = LessonProgress(contentVersion: 1, sentenceIndex: 2, positionMs: 0, completed: false)
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/me/lessons/20/progress":
                XCTAssertEqual(request.httpMethod, "PUT")
                XCTAssertEqual(try JSONDecoder().decode(LessonProgress.self, from: requestBodyData(request)), progress)
                return MockHTTPResponse(statusCode: 204)
            case "/api/v1/lessons/20": return try homeLessonResponse()
            case "/api/v1/courses/7/lessons": return try homeDirectoryResponse(["20"])
            default:
                XCTFail("不应保存其他课文或请求媒体")
                return MockHTTPResponse(statusCode: 500)
            }
        }
        let service = lessonsTestService(harness)
        service.progressSaver(lessonId: "20").schedule(progress)
        let model = HomeLessonModel(service: service)
        await model.refresh(try homeHistoryEntry(), courses: homeCourses)
        XCTAssertEqual(harness.requests.map { $0.url?.path }, [
            "/api/v1/me/lessons/20/progress", "/api/v1/lessons/20", "/api/v1/courses/7/lessons"
        ])
        XCTAssertEqual(model.percent, 67)
        XCTAssertNil(model.errorMessage)
    }

    func testPercentUsesRestoredZeroBasedIndexAndHandlesCompletionAndEmptyContent() async throws {
        // 版本过期、越界索引、非法播放位置均由 restoredProgress 归零，不能显示旧完成度。
        let cases: [(Int, Int, Int, Int, Bool, Int)] = [
            (3, 0, 1, 0, false, 0), (3, 1, 1, 0, false, 33),
            (3, 2, 1, 0, false, 67), (8, 1, 1, 0, false, 13),
            (3, 0, 1, 0, true, 100), (0, 0, 1, 0, false, 0),
            (3, 2, 2, 0, true, 0), (3, 9, 1, 0, true, 0),
            (3, 2, 1, -1, false, 0)
        ]
        for (count, index, version, position, completed, expected) in cases {
            let harness = try NetworkTestHarness { request in
                if request.url?.path == "/api/v1/lessons/20" {
                    return try homeLessonResponse(count: count, index: index, progressVersion: version,
                                                  position: position, completed: completed)
                }
                return try homeDirectoryResponse(["20"])
            }
            let model = HomeLessonModel(service: lessonsTestService(harness))
            XCTAssertNil(model.percent)
            await model.refresh(try homeHistoryEntry(), courses: homeCourses)
            XCTAssertEqual(model.percent, expected, "句数 \(count)，索引 \(index)，进度版本 \(version)")
            XCTAssertNil(model.errorMessage)
        }
    }

    func testNilEntryClearsSnapshotWithoutRequests() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/lessons/20" { return try homeLessonResponse() }
            return try homeDirectoryResponse(["20"])
        }
        let model = HomeLessonModel(service: lessonsTestService(harness))
        await model.refresh(try homeHistoryEntry(), courses: homeCourses)
        let count = harness.requests.count
        await model.refresh(nil)
        XCTAssertEqual(harness.requests.count, count)
        XCTAssertNil(model.detail)
        XCTAssertNil(model.courseTitle)
        XCTAssertNil(model.lessonNumber)
        XCTAssertNil(model.percent)
        XCTAssertNil(model.errorMessage)
    }

    func testRepeatingCourseCursorStopsAndPublishesNoPartialSnapshot() async throws {
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/lessons/20" { return try homeLessonResponse() }
            return try homePageResponse([], next: "8")
        }
        let model = HomeLessonModel(service: lessonsTestService(harness))
        await model.refresh(try homeHistoryEntry())
        XCTAssertEqual(harness.requests.count, 3)
        XCTAssertNil(model.detail)
        XCTAssertNil(model.lessonNumber)
        XCTAssertNotNil(model.errorMessage)
    }

    func testDirectoryFailureCanRetryWithoutPublishingWrongCourseNumber() async throws {
        // 第一次目录混入其他课程，第二次恢复正常；真实导航模型负责拒绝错误目录。
        let stub = HomeLessonResponseSequence([
            try homeDirectoryResponse(["20"], courseId: "8"),
            try homeDirectoryResponse(["90", "20"])
        ])
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/lessons/20" { return try homeLessonResponse() }
            return stub.next()
        }
        let model = HomeLessonModel(service: lessonsTestService(harness))
        await model.refresh(try homeHistoryEntry(), courses: homeCourses)
        XCTAssertNil(model.detail)
        XCTAssertNil(model.lessonNumber)
        XCTAssertNotNil(model.errorMessage)
        await model.refresh(try homeHistoryEntry(), courses: homeCourses)
        XCTAssertEqual(model.lessonNumber, 2)
        XCTAssertNil(model.errorMessage)
    }

    func testCancellationAndRapidSameAccountReentryDoNotKeepOldRequestAlive() async throws {
        // 分别覆盖调用方离页取消，以及同一模型直接发起新刷新两种情况。
        for cancelParent in [true, false] {
            let started = expectation(description: "旧正文请求已挂起")
            let stopped = expectation(description: "旧正文请求已取消")
            let first = MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            let stub = HomeLessonResponseSequence([first, try homeLessonResponse(index: 1)])
            let harness = try NetworkTestHarness { request in
                if request.url?.path == "/api/v1/lessons/20" {
                    let response = stub.next()
                    if response.keepsConnectionOpen { started.fulfill() }
                    return response
                }
                return try homeDirectoryResponse(["20"])
            }
            let model = HomeLessonModel(service: lessonsTestService(harness))
            let entry = try homeHistoryEntry()
            let firstRefresh = Task { await model.refresh(entry, courses: homeCourses) }
            defer { firstRefresh.cancel() }
            await fulfillment(of: [started], timeout: 3)
            if cancelParent { firstRefresh.cancel() }
            await model.refresh(entry, courses: homeCourses)
            await firstRefresh.value
            await fulfillment(of: [stopped], timeout: 3)
            XCTAssertEqual(model.percent, 33, "旧刷新结束不能清空或覆盖同账号的新结果")
            XCTAssertEqual(model.lessonNumber, 1)
            XCTAssertNil(model.errorMessage)
        }
    }

    func testAlreadyCancelledTaskAndExpiredSessionDoNotRequestData() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("已取消任务或旧账号不能发出请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let model = HomeLessonModel(service: lessonsTestService(harness, context: context))
        let entry = try homeHistoryEntry()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await model.refresh(entry, courses: homeCourses)
        }
        await task.value
        context.advance()
        await model.refresh(entry, courses: homeCourses)
        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertNil(model.detail)
        XCTAssertNil(model.errorMessage)
    }
}

// 以下辅助函数只生成服务器响应，不提前计算课次或百分比，确保断言验证的是生产代码。
private let homeCourses = [LessonCourse(id: "7", title: "课程七", description: "")]

private func homeHistoryEntry() throws -> LessonHistoryEntry {
    let response = try homeLessonResponse()
    return LessonHistoryEntry(lesson: try JSONDecoder().decode(LessonDetail.self, from: XCTUnwrap(response.chunks.first)))
}

private func homeLessonResponse(id: String = "20", count: Int = 3, index: Int = 2,
                                progressVersion: Int = 1, position: Int = 0,
                                completed: Bool = false) throws -> MockHTTPResponse {
    let sentences = (0..<count).map { ["text": "Sentence \($0)", "translation": "句子 \($0)"] }
    let progress: [String: Any] = ["contentVersion": progressVersion, "sentenceIndex": index,
                                   "positionMs": position, "completed": completed]
    let json: [String: Any] = ["id": id, "courseId": "7", "title": "真实正文", "version": 1,
                               "sentences": sentences, "progress": progress]
    return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
}

private func homeDirectoryResponse(_ ids: [String], next: String? = nil,
                                   courseId: String = "7") throws -> MockHTTPResponse {
    let items: [[String: Any]] = ids.map {
        ["id": $0, "courseId": courseId, "title": "课文 \($0)", "currentVersion": 1,
         "updatedAt": "2026-12-08T00:00:00Z"]
    }
    return try homePageResponse(items, next: next)
}

private func homePageResponse(_ items: [[String: Any]], next: String? = nil) throws -> MockHTTPResponse {
    let json: [String: Any] = ["items": items, "nextAfterId": next.map { $0 as Any } ?? NSNull()]
    return MockHTTPResponse(chunks: [try JSONSerialization.data(withJSONObject: json)])
}

/// URLSession 回调位于后台线程，用锁保护响应队列，避免测试本身引入数据竞争。
private final class HomeLessonResponseSequence {
    private let lock = NSLock()
    private var responses: [MockHTTPResponse]

    init(_ responses: [MockHTTPResponse]) { self.responses = responses }

    func next() -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        guard !responses.isEmpty else {
            XCTFail("出现脚本之外的额外请求")
            return MockHTTPResponse(statusCode: 500)
        }
        return responses.removeFirst()
    }
}

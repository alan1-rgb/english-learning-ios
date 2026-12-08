import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class LessonNavigationTests: XCTestCase {
    func testAdjacentLessonsFollowDirectoryOrderAcrossPagesAndStopAtEdges() async throws {
        // ID 故意不连续且不按数字排序，确保按钮沿用目录顺序，而不是做 ID 加减或自行排序。
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/courses/7/lessons")
            let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let cursor = query.first { $0.name == "afterId" }?.value
            if cursor == nil {
                return MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"90","courseId":"7","title":"第一课","currentVersion":1,"updatedAt":"2026-12-08T00:00:00Z"}],"nextAfterId":"123"}"#.utf8)])
            }
            XCTAssertEqual(cursor, "123")
            return MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"90","courseId":"7","title":"重叠项","currentVersion":1,"updatedAt":"2026-12-08T00:00:00Z"},{"id":"20","courseId":"7","title":"第二课","currentVersion":1,"updatedAt":"2026-12-08T00:00:00Z"},{"id":"800","courseId":"7","title":"第三课","currentVersion":1,"updatedAt":"2026-12-08T00:00:00Z"}],"nextAfterId":null}"#.utf8)])
        }
        let model = LessonNavigationModel(lessonId: "20", courseId: "7", service: lessonsTestService(harness))
        XCTAssertNil(model.previous)
        XCTAssertNil(model.next)
        await model.load()
        XCTAssertEqual(model.lessons.map(\.id), ["90", "20", "800"], "分页重叠应去重并保持目录顺序")
        XCTAssertEqual(model.lessons.first?.title, "第一课", "保留首次出现的条目")
        XCTAssertEqual(model.previous?.id, "90")
        XCTAssertEqual(model.next?.id, "800")
        model.select("90")
        XCTAssertNil(model.previous)
        XCTAssertEqual(model.next?.id, "20")
        model.select("800")
        XCTAssertEqual(model.lessonId, "90", "不能跳过相邻课文")
        model.select("20")
        model.select("800")
        XCTAssertNil(model.next)
        XCTAssertEqual(model.previous?.id, "20")
        await model.load()
        XCTAssertEqual(harness.requests.count, 2, "切课复用目录，不重复请求全部分页")
    }

    func testRepeatedCursorFailsWithoutPublishingPartialNeighbors() async throws {
        // 后端循环游标必须停止请求；半份目录不能作为可信的上一课/下一课列表。
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"items":[],"nextAfterId":"8"}"#.utf8)])
        }
        let model = LessonNavigationModel(lessonId: "20", courseId: "7", service: lessonsTestService(harness))
        await model.load()
        XCTAssertEqual(harness.requests.count, 2)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.previous)
        XCTAssertNil(model.next)
    }

    func testFailedDirectoryCanBeRetriedAndRejectsForeignCourse() async throws {
        let failed = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 503) }
        let model = LessonNavigationModel(lessonId: "20", courseId: "7", service: lessonsTestService(failed))
        await model.load()
        await model.load()
        XCTAssertEqual(failed.requests.count, 2, "加载失败后允许用户显式重试")
        XCTAssertEqual(model.lessonId, "20")
        XCTAssertNotNil(model.errorMessage)

        let foreign = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"items":[{"id":"20","courseId":"8","title":"别的课程","currentVersion":1,"updatedAt":"2026-12-08T00:00:00Z"}],"nextAfterId":null}"#.utf8)])
        }
        let invalid = LessonNavigationModel(lessonId: "20", courseId: "7", service: lessonsTestService(foreign))
        await invalid.load()
        XCTAssertNotNil(invalid.errorMessage)
        XCTAssertTrue(invalid.lessons.isEmpty)
    }
}

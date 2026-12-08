import Foundation
import XCTest
@testable import EnglishLearning

/// 复用词书的词典字段，再补齐 Notebook 的用户状态；这里仅生成 JSON，不替代生产服务。
func notebookWordFixture(_ id: String = "101", version: Int64 = 7,
                         status: NotebookStatus = .active,
                         favorite: Bool = true, mistaken: Bool = true) -> [String: Any] {
    var row = wordbookWordFixture(id)
    row["favorite"] = favorite
    row["mistaken"] = mistaken
    row["version"] = version
    row["status"] = status.rawValue
    row["dueAt"] = "2026-12-09T10:30:00Z"
    row["firstLearnedAt"] = "2026-12-01T08:00:00Z"
    row["state"] = "REVIEW"
    return row
}

/// Any 允许测试同时提供字符串游标、Int64 游标和显式 null，检查真实解码兼容性。
func notebookRows(_ rows: [[String: Any]], next: Any = NSNull()) throws -> MockHTTPResponse {
    try wordbookJSON(["items": rows, "nextAfterId": next])
}

func notebookPage(_ ids: [String], next: Any = NSNull(), version: Int64 = 7,
                  status: NotebookStatus = .active) throws -> MockHTTPResponse {
    try notebookRows(ids.map { notebookWordFixture($0, version: version, status: status) }, next: next)
}

func notebookCounts(_ favorite: Int64 = 11, mistaken: Int64 = 22,
                    paused: Int64 = 33, mastered: Int64 = 44) throws -> MockHTTPResponse {
    try wordbookJSON(["favorite": favorite, "mistaken": mistaken, "paused": paused, "mastered": mastered])
}

func notebookStatus(_ status: NotebookStatus, version: Int64 = 8,
                    wordId: Any = "101") throws -> MockHTTPResponse {
    try wordbookJSON(["wordId": wordId, "status": status.rawValue, "version": version])
}

func notebookTestService(_ harness: NetworkTestHarness) -> NotebookService {
    NotebookService(client: wordbookTestClient(harness))
}

/// 只用于服务方法需要传入词条的情况；列表与练习测试的词条始终从实际 GET 中获得。
func notebookModelFixture() throws -> NotebookWord {
    try JSONDecoder().decode(NotebookWord.self, from: JSONSerialization.data(withJSONObject: notebookWordFixture()))
}

/// 检查练习分页请求，确保没有误用正式学习的预览或队列接口；掌握写入另行核验正文。
func notebookAssertPracticeRequest(_ request: URLRequest,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertEqual(request.httpMethod, "GET", file: file, line: line)
    XCTAssertEqual(request.url?.path, "/api/v1/me/words", file: file, line: line)
    let query = try wordbookQuery(request)
    XCTAssertEqual(Set(query.keys), Set(["filter", "afterId", "limit"]), file: file, line: line)
    XCTAssertEqual(query["limit"], "50", file: file, line: line)
    // paused 是生词合并分页的第二条流，仍然只读取既有接口。
    XCTAssertTrue(["favorite", "mistaken", "paused"].contains(query["filter"] ?? ""), file: file, line: line)
    XCTAssertNotNil(query["afterId"], file: file, line: line)
    XCTAssertNil(request.httpBody, file: file, line: line)
    XCTAssertNil(request.httpBodyStream, file: file, line: line)
}

/// 在 URLProtocol 后台回调中暂扣响应，由测试在状态切换完成后释放。
/// 等待带上限，且测试使用 defer 释放，断言失败时也不会永久卡住网络线程。
final class NotebookResponseGate {
    let started: XCTestExpectation
    private let semaphore = DispatchSemaphore(value: 0)

    init(_ started: XCTestExpectation) { self.started = started }

    func wait() {
        started.fulfill()
        if semaphore.wait(timeout: .now() + 5) != .success {
            XCTFail("未及时释放 Notebook 测试响应")
        }
    }

    func release() { semaphore.signal() }
}

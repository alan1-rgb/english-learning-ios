import Foundation
import Combine
import XCTest
@testable import EnglishLearning

@MainActor
final class WordbookListModelTests: XCTestCase {
    func testInitialFailureCanRetryAndFailedRefreshKeepsExistingBooks() async throws {
        let script = WordbookResponseScript([
            MockHTTPResponse(statusCode: 500),
            try wordbookJSON([wordbookFixture()]),
            MockHTTPResponse(statusCode: 503),
            try wordbookJSON([] as [[String: Any]])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookListModel(service: wordbookTestService(harness))
        await model.loadIfNeeded()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        await model.loadIfNeeded()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertEqual(model.books.map(\.id), ["42"])
        XCTAssertNil(model.errorMessage)
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, 2, "已加载页面重现时不应重复读取")
        await model.refresh()
        XCTAssertEqual(model.books.map(\.id), ["42"], "刷新失败仍保留旧行")
        XCTAssertNotNil(model.errorMessage)
        await model.refresh()
        XCTAssertTrue(model.books.isEmpty)
        XCTAssertTrue(model.hasLoaded, "空数组也是一次成功加载")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(harness.requests.count, 4)
    }

    func testQueuedRefreshSurvivesCancellationOfOldGetAndAppliesNewCount() async throws {
        let started = expectation(description: "旧词数 GET 已挂起")
        let refreshed = expectation(description: "待处理 GET 已应用新词数")
        let script = WordbookResponseScript([
            try wordbookJSON([wordbookFixture()]), MockHTTPResponse(keepsConnectionOpen: true),
            try wordbookJSON([wordbookFixture(count: 7)])
        ])
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/books")
            let response = script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = WordbookListModel(service: wordbookTestService(harness))
        await model.refresh()
        // 延迟刷新由模型自己的 Task 执行，等待旧任务结束并不代表新状态已应用。
        // 订阅词数变化而非 sleep，既能可靠等待，也能发现只发了 GET 却没有更新模型的错误。
        let subscription = model.$books.sink { books in
            if books.first?.wordCount == 7 { refreshed.fulfill() }
        }
        defer { subscription.cancel() }
        let oldRefresh = Task { await model.refresh() }
        defer { oldRefresh.cancel() }
        await fulfillment(of: [started], timeout: 2)
        await model.refresh()
        XCTAssertEqual(harness.requests.count, 2, "忙碌时应记下刷新需求，不能并行发送 GET")
        XCTAssertEqual(model.books.first?.wordCount, 2)
        oldRefresh.cancel()
        await oldRefresh.value
        await fulfillment(of: [refreshed], timeout: 2)
        XCTAssertEqual(model.books.first?.wordCount, 7)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isBusy)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 3, "旧任务取消不能吞掉已入队的词数刷新")
    }

    func testCancellationOfAlreadyStartedQueuedGetRetriesOnFreshTask() async throws {
        let oldStarted = expectation(description: "修改前的词数读取尚未完成")
        let queuedStarted = expectation(description: "排队刷新已开始读取")
        let refreshed = expectation(description: "取消后的独立刷新已应用新词数")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let oldResponse = try wordbookJSON([wordbookFixture(count: 3)])
        let script = WordbookResponseScript([
            try wordbookJSON([wordbookFixture()]), oldResponse,
            MockHTTPResponse(keepsConnectionOpen: true),
            try wordbookJSON([wordbookFixture(count: 7)])
        ])
        let harness = try NetworkTestHarness { request in
            let response = script.handle(request)
            if response.chunks == oldResponse.chunks {
                oldStarted.fulfill()
                guard release.wait(timeout: .now() + 5) == .success else {
                    XCTFail("未释放旧词数响应")
                    return MockHTTPResponse(statusCode: 500)
                }
            }
            if response.keepsConnectionOpen { queuedStarted.fulfill() }
            return response
        }
        let model = WordbookListModel(service: wordbookTestService(harness))
        await model.refresh()
        let subscription = model.$books.sink { books in
            if books.first?.wordCount == 7 { refreshed.fulfill() }
        }
        defer { subscription.cancel() }
        let refresh = Task { await model.refresh() }
        defer { refresh.cancel() }
        await fulfillment(of: [oldStarted], timeout: 2)
        await model.refresh()
        release.signal()
        await fulfillment(of: [queuedStarted], timeout: 2)
        XCTAssertEqual(model.books.first?.wordCount, 3)
        // 排队需求已被第二次 GET 领取，此时取消也必须保留这份尚未完成的刷新职责。
        refresh.cancel()
        await refresh.value
        await fulfillment(of: [refreshed], timeout: 2)
        XCTAssertEqual(model.books.first?.wordCount, 7)
        XCTAssertFalse(model.isBusy)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.count, 4)
    }

    func testQueuedRefreshRunsAfterCancelledCreateOrSelectionReleasesBusyState() async throws {
        // 创建和选书都通过 defer 释放忙碌状态，分别验证两条出口都能恢复待处理刷新。
        for creating in [true, false] {
            let started = expectation(description: creating ? "创建请求挂起" : "选书请求挂起")
            let refreshed = expectation(description: "写请求结束后已刷新词数")
            let script = WordbookResponseScript([
                try wordbookJSON([wordbookFixture()]), MockHTTPResponse(keepsConnectionOpen: true),
                try wordbookJSON([wordbookFixture(count: 7)])
            ])
            let harness = try NetworkTestHarness { request in
                let response = script.handle(request)
                if response.keepsConnectionOpen { started.fulfill() }
                return response
            }
            let model = WordbookListModel(service: wordbookTestService(harness))
            await model.refresh()
            let subscription = model.$books.sink { books in
                if books.first?.wordCount == 7 { refreshed.fulfill() }
            }
            defer { subscription.cancel() }
            let mutation = Task {
                if creating { _ = await model.create(name: "新词书") }
                else { await model.select(bookId: "42", enabled: true, priority: 20) }
            }
            defer { mutation.cancel() }
            await fulfillment(of: [started], timeout: 2)
            XCTAssertTrue(model.isBusy)
            await model.refresh()
            await model.refresh()
            XCTAssertEqual(harness.requests.count, 2)
            mutation.cancel()
            await mutation.value
            await fulfillment(of: [refreshed], timeout: 2)
            XCTAssertEqual(model.books.first?.wordCount, 7)
            XCTAssertFalse(model.isBusy)
            XCTAssertNil(model.errorMessage)
            XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", creating ? "POST" : "PUT", "GET"],
                           "忙碌期间的多次刷新需求应合并成一个后续 GET")
            XCTAssertEqual(harness.requests.last?.url?.path, "/api/v1/books")
        }
    }

    func testSelect204KeepsBothUpdatedFieldsWithoutExtraGet() async throws {
        let script = WordbookResponseScript([
            try wordbookJSON([wordbookFixture()]), MockHTTPResponse(statusCode: 204)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookListModel(service: wordbookTestService(harness))
        await model.refresh()
        await model.select(bookId: "42", enabled: true, priority: 75)
        XCTAssertEqual(model.books.first?.enabled, true)
        XCTAssertEqual(model.books.first?.newWordPriority, 75)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.savingBookId)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "PUT"])
        XCTAssertEqual(harness.requests.last?.url?.path, "/api/v1/me/books/42")
    }

    func testFailedSelectionShowsOptimisticStateThenRestoresWholeBook() async throws {
        let started = expectation(description: "选书 PUT 已到达，响应尚未返回")
        let release = DispatchSemaphore(value: 0)
        // 只暂停 URLProtocol 的后台处理器，不阻塞 MainActor，因此仍能检查界面中的乐观状态。
        // 超时防止断言异常导致永久挂起；defer 保证测试提前退出时也会释放处理器。
        defer { release.signal() }
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "GET" { return try wordbookJSON([wordbookFixture()]) }
            XCTAssertEqual(request.httpMethod, "PUT")
            XCTAssertEqual(request.url?.path, "/api/v1/me/books/42")
            started.fulfill()
            guard release.wait(timeout: .now() + 5) == .success else {
                XCTFail("测试未及时释放选书响应")
                return MockHTTPResponse(statusCode: 500)
            }
            return MockHTTPResponse(statusCode: 503)
        }
        let model = WordbookListModel(service: wordbookTestService(harness))
        await model.refresh()
        let original = model.books
        let saving = Task { await model.select(bookId: "42", enabled: true, priority: 1000) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(model.books.first?.enabled, true)
        XCTAssertEqual(model.books.first?.newWordPriority, 1000)
        XCTAssertEqual(model.savingBookId, "42")
        XCTAssertTrue(model.isBusy)
        XCTAssertNil(model.errorMessage)
        // 保存中的重复编辑应直接返回，避免另一 PUT 覆盖当前乐观更新。
        // 忙碌刷新改由专门的回归测试验证：它会排队，而不是被丢弃。
        await model.select(bookId: "42", enabled: false, priority: 1)
        XCTAssertEqual(harness.requests.count, 2)
        release.signal()
        await saving.value
        XCTAssertEqual(model.books, original, "失败应恢复整个 BookView，而非只恢复 enabled")
        XCTAssertNotNil(model.errorMessage)
        XCTAssertNil(model.savingBookId)
        XCTAssertFalse(model.isBusy)
        // 回滚后用户保存原值属于成功的无变化操作，应清除旧错误并允许表单正常关闭。
        await model.select(bookId: "42", enabled: false, priority: 10)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.books, original)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testUnchangedUnknownAndInvalidPrioritySelectionsDoNotSendPut() async throws {
        let script = WordbookResponseScript([try wordbookJSON([wordbookFixture()])])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookListModel(service: wordbookTestService(harness))
        await model.refresh()
        let original = model.books
        await model.select(bookId: "42", enabled: false, priority: 10)
        await model.select(bookId: "999", enabled: true, priority: 20)
        for priority in [-1, 1001] {
            await model.select(bookId: "42", enabled: true, priority: priority)
            XCTAssertNotNil(model.errorMessage)
        }
        XCTAssertEqual(model.books, original)
        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertFalse(model.isBusy)
    }

    func testCreate201RefreshesAuthoritativeListAndTrimsName() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/books")
            if request.httpMethod == "POST" {
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String])
                XCTAssertEqual(body, ["name": "考试词书"])
                return try wordbookJSON(wordbookFixture(id: "43", count: 0), status: 201)
            }
            XCTAssertEqual(request.httpMethod, "GET")
            // GET 的词数和顺序刻意不同，证明模型采用刷新结果，而非只把 POST 响应追加在末尾。
            return try wordbookJSON([wordbookFixture(id: "43", count: 7), wordbookFixture()])
        }
        let model = WordbookListModel(service: wordbookTestService(harness))
        let created = await model.create(name: " \n考试词书\t ")
        XCTAssertTrue(created)
        XCTAssertEqual(model.books.map(\.id), ["43", "42"])
        XCTAssertEqual(model.books.first?.wordCount, 7)
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNotNil(model.notice)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["POST", "GET"])
    }

    func testCreateSuccessFollowedByFailedGetKeepsBookAndRetryOnlyGets() async throws {
        let script = WordbookResponseScript([
            try wordbookJSON([wordbookFixture()]),
            try wordbookJSON(wordbookFixture(id: "43", count: 0), status: 201),
            MockHTTPResponse(statusCode: 500),
            try wordbookJSON([wordbookFixture(), wordbookFixture(id: "43", count: 3)])
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookListModel(service: wordbookTestService(harness))
        await model.refresh()
        let created = await model.create(name: "考试词书")
        // true 告诉界面关闭创建表单；GET 失败不能伪装成 POST 失败，否则用户会误建第二本。
        XCTAssertTrue(created)
        XCTAssertEqual(model.books.map(\.id), ["42", "43"])
        XCTAssertEqual(model.books.last?.wordCount, 0)
        XCTAssertNotNil(model.notice)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isBusy)
        await model.refresh()
        XCTAssertEqual(model.books.map(\.id), ["42", "43"])
        XCTAssertEqual(model.books.last?.wordCount, 3)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "POST", "GET", "GET"])
        XCTAssertTrue(harness.requests.allSatisfy { $0.url?.path == "/api/v1/books" })
    }

    func testFailedPostDoesNotFetchOrClaimCreationAndInvalidNamesDoNotSendRequests() async throws {
        let script = WordbookResponseScript([MockHTTPResponse(statusCode: 500)])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = WordbookListModel(service: wordbookTestService(harness))
        // Java 的字符串长度按 UTF-16 计数；补充字符虽然只有 128 个，仍占 256 个单位。
        for name in [" \n\t", String(repeating: "a", count: 256), String(repeating: "𠮷", count: 128)] {
            let created = await model.create(name: name)
            XCTAssertFalse(created)
            XCTAssertNotNil(model.errorMessage)
        }
        XCTAssertTrue(harness.requests.isEmpty)
        let created = await model.create(name: "有效名称")
        XCTAssertFalse(created)
        XCTAssertTrue(model.books.isEmpty)
        XCTAssertNil(model.notice)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["POST"])
    }
}

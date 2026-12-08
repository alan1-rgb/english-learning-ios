import Foundation
import XCTest
@testable import EnglishLearning

/// 网络测试走真实 APIClient 和 URLProtocol；模型测试注入闭包，分别检查请求契约与页面状态。
@MainActor
final class DictionaryTagsTests: XCTestCase {
    func testTagsGETPreservesRawTokensInt64CountsAndServerMessage() async throws {
        // 数量超过 Double 能精确表示的整数范围；不能先转浮点数再还原，也不能合并大小写不同的标签。
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/api/v1/word-tags")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dictionary-test-token")
            return MockHTTPResponse(chunks: [Data(#"{"items":[{"tag":"CET4","wordCount":9223372036854775807},{"tag":"cet4","wordCount":0},{"tag":"原始&+/?#%标记","wordCount":9007199254740993}],"message":"  服务端原始统计说明\n"}"#.utf8)])
        }
        let service = dictionaryTestService(harness)
        let model = DictionaryTagsModel(fetch: service.tags)
        await model.loadIfNeeded()

        XCTAssertEqual(model.tags.map(\.tag), ["CET4", "cet4", "原始&+/?#%标记"])
        XCTAssertEqual(model.tags.map(\.id), model.tags.map(\.tag))
        XCTAssertEqual(model.tags.map(\.wordCount), [Int64.max, 0, 9_007_199_254_740_993])
        XCTAssertEqual(model.message, "  服务端原始统计说明\n")
        XCTAssertEqual(model.explanation, model.message, "说明只能判断是否为空，展示时必须保留原文")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.errorMessage)
        await model.loadIfNeeded()
        XCTAssertEqual(harness.requests.count, 1, "已加载的目录不应因视图再次出现而重复请求")
    }

    func testEmptyDirectoryAndMissingNullOrBlankMessageUseLocalExplanation() async throws {
        // 缺少 message、显式 null 和空白文案都是合法响应；空目录也应标记为加载完成。
        for fixture in [#"{"items":[]}"#, #"{"items":[],"message":null}"#,
                        #"{"items":[],"message":" \n\t "}"#] {
            let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [Data(fixture.utf8)]) }
            let service = dictionaryTestService(harness)
            let model = DictionaryTagsModel(fetch: service.tags)
            await model.loadIfNeeded()
            XCTAssertTrue(model.tags.isEmpty)
            XCTAssertTrue(model.hasLoaded)
            XCTAssertNil(model.errorMessage)
            XCTAssertEqual(model.explanation, "标签来自词条的原始标记，词数为已导入的共享词条数。")
            await model.loadIfNeeded()
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testInitialFailureCanRetryAndFailedRefreshPreservesLoadedDirectory() async {
        var calls = 0
        let original = DictionaryTag(tag: "CET4", wordCount: 12)
        let replacement = DictionaryTag(tag: "cet6", wordCount: 34)
        let model = DictionaryTagsModel(fetch: {
            calls += 1
            switch calls {
            case 1, 3: throw URLError(.notConnectedToInternet)
            case 2: return DictionaryTagsResponse(items: [original], message: "原说明")
            default: return DictionaryTagsResponse(items: [replacement], message: "新说明")
            }
        })
        await model.loadIfNeeded()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertTrue(model.tags.isEmpty)
        XCTAssertNotNil(model.errorMessage, "首次请求失败不能被当作成功的空目录")
        XCTAssertFalse(model.isLoading)

        await model.loadIfNeeded()
        XCTAssertEqual(model.tags, [original])
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.errorMessage)
        // 刷新错误应保留已展示的数据；用户再次刷新成功后才用新响应替换它。
        await model.refresh()
        XCTAssertEqual(model.tags, [original])
        XCTAssertEqual(model.message, "原说明")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        await model.refresh()
        XCTAssertEqual(model.tags, [replacement])
        XCTAssertEqual(model.message, "新说明")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(calls, 4)
    }

    func testRepeatedLoadWhileRequestIsPendingFetchesOnlyOnce() async throws {
        let gate = DictionaryTestGate()
        defer { gate.releaseAll() }
        var calls = 0
        let model = DictionaryTagsModel(fetch: {
            calls += 1
            try await gate.wait()
            return DictionaryTagsResponse(items: [], message: nil)
        })
        let first = Task { await model.loadIfNeeded() }
        try await gate.waitForCount(1)
        XCTAssertTrue(model.isLoading)
        await model.loadIfNeeded()
        await model.loadIfNeeded()
        XCTAssertEqual(calls, 1, "请求尚未返回时，重复进入页面只能共享这次加载")
        gate.releaseAll()
        await first.value
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
    }

    func testCancellationAndPageRemovalIgnoreLateResponseAndAllowLoadingAgain() async throws {
        // 闸门故意不响应取消，确保即使底层迟到返回成功，页面也不会发布过期结果。
        for leavePage in [false, true] {
            let gate = DictionaryTestGate()
            defer { gate.releaseAll() }
            var calls = 0
            let tag = DictionaryTag(tag: "cet4", wordCount: 1)
            let model = DictionaryTagsModel(fetch: {
                calls += 1
                if calls == 1 { try await gate.wait() }
                return DictionaryTagsResponse(items: [tag], message: "说明")
            })
            let pending = Task { await model.loadIfNeeded() }
            try await gate.waitForCount(1)
            if leavePage { model.cancel() } else { pending.cancel() }
            gate.releaseAll()
            await pending.value
            XCTAssertTrue(model.tags.isEmpty)
            XCTAssertNil(model.message)
            XCTAssertFalse(model.hasLoaded)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.errorMessage, "取消不是加载失败，不应向用户展示错误")
            await model.loadIfNeeded()
            XCTAssertEqual(model.tags, [tag])
            XCTAssertTrue(model.hasLoaded)
            XCTAssertEqual(calls, 2)
        }
    }

    func testOldResponseCannotPublishOrStopNewRefreshLoadingIndicator() async throws {
        let oldGate = DictionaryTestGate()
        let refreshGate = DictionaryTestGate()
        defer { oldGate.releaseAll(); refreshGate.releaseAll() }
        var calls = 0
        let latest = DictionaryTag(tag: "new", wordCount: 2)
        let model = DictionaryTagsModel(fetch: {
            calls += 1
            if calls == 1 {
                try await oldGate.wait()
                return DictionaryTagsResponse(items: [DictionaryTag(tag: "old", wordCount: 1)], message: "旧说明")
            }
            try await refreshGate.wait()
            return DictionaryTagsResponse(items: [latest], message: "新说明")
        })
        let old = Task { await model.loadIfNeeded() }
        try await oldGate.waitForCount(1)
        let refresh = Task { await model.refresh() }
        try await refreshGate.waitForCount(1)
        // 先释放旧请求，此时刷新仍在途；旧请求的 defer 也不能关闭新请求的加载提示。
        oldGate.releaseAll()
        await old.value
        XCTAssertTrue(model.isLoading)
        XCTAssertFalse(model.hasLoaded)
        XCTAssertTrue(model.tags.isEmpty)
        XCTAssertNil(model.message)
        XCTAssertNil(model.errorMessage)
        refreshGate.releaseAll()
        await refresh.value
        XCTAssertEqual(model.tags, [latest])
        XCTAssertEqual(model.message, "新说明")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(calls, 2)
    }

    func testLateFailureCannotOverwriteSuccessfulRefresh() async throws {
        let gate = DictionaryTestGate()
        defer { gate.releaseAll() }
        var calls = 0
        let latest = DictionaryTag(tag: "new", wordCount: 2)
        let model = DictionaryTagsModel(fetch: {
            calls += 1
            if calls == 1 {
                try await gate.wait()
                throw URLError(.timedOut)
            }
            return DictionaryTagsResponse(items: [latest], message: "新说明")
        })
        let old = Task { await model.loadIfNeeded() }
        try await gate.waitForCount(1)
        await model.refresh()
        gate.releaseAll()
        await old.value
        XCTAssertEqual(model.tags, [latest])
        XCTAssertEqual(model.message, "新说明")
        XCTAssertNil(model.errorMessage, "旧请求的错误不能覆盖刷新成功状态")
        XCTAssertTrue(model.hasLoaded)
        XCTAssertFalse(model.isLoading)
    }

    func testOldAccountCannotRequestTags() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧账号的标签服务不得发出网络请求")
            return MockHTTPResponse()
        }
        let service = dictionaryTestService(harness, context: context)
        context.advance()
        do {
            _ = try await service.tags()
            XCTFail("切换账号后，旧服务应抛出取消错误")
        } catch is CancellationError { }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

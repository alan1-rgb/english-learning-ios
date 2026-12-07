import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实 APIClient 和进程内 URLProtocol：不仅断言按钮状态，也核对是否真的发出了请求。
@MainActor
final class ExamplesModelTests: XCTestCase {
    func testUnknownAndDisabledCapabilitiesNeverGenerateEvenWhenCalledDirectly() async throws {
        // 同时覆盖两个开关不一致的响应，不能只检查 configured 或只检查 examplesAvailable。
        for (configured, available) in [(false, false), (false, true), (true, false)] {
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return examplesModelJSON("""
                {"configured":\(configured),"examplesAvailable":\(available),"message":"服务由管理员关闭"}
                """)
            }
            let model = ExamplesModel(service: examplesTestService(harness))
            model.open(.word(id: "7"))
            await model.generate()
            XCTAssertFalse(model.canOpen)
            XCTAssertNil(model.target)
            XCTAssertTrue(harness.requests.isEmpty, "能力未知时不能尝试查缓存或生成")

            await model.refreshCapability()
            XCTAssertFalse(model.isChecking)
            XCTAssertFalse(model.canOpen)
            XCTAssertEqual(model.capabilityNotice, "服务由管理员关闭")
            model.open(.word(id: "7"))
            await model.generate()
            XCTAssertFalse(model.canGenerate)
            XCTAssertEqual(harness.requests.count, 1, "禁用时只有能力 GET，不应产生 POST")
        }
    }

    func testCapabilityFailureCanRetryWithoutAutomaticallyGenerating() async throws {
        let script = ExamplesModelScript([
            MockHTTPResponse(statusCode: 503), examplesModelCapability, examplesModelResult()
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = ExamplesModel(service: examplesTestService(harness))
        await model.refreshCapability()
        XCTAssertNotNil(model.capabilityError)
        XCTAssertFalse(model.canOpen)
        XCTAssertFalse(model.isChecking)
        await model.refreshCapability()
        XCTAssertNil(model.capabilityError)
        XCTAssertNil(model.capabilityNotice)
        XCTAssertTrue(model.canOpen)
        model.open(.word(id: "7"))
        XCTAssertEqual(harness.requests.count, 2, "展开只展示说明，不能未经点击就调用 AI")
        XCTAssertTrue(model.canGenerate)
        await model.generate()
        XCTAssertEqual(model.response?.status, "ready")
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "GET", "POST"])
    }

    func testIncompleteTargetsCannotOpenOrSendRequests() async throws {
        let harness = try NetworkTestHarness { _ in examplesModelCapability }
        let model = ExamplesModel(service: examplesTestService(harness))
        await model.refreshCapability()
        let invalid: [ExamplesTarget] = [
            .word(id: nil), .word(id: ""), .word(id: "0"),
            .sentence(lessonId: nil, contentVersion: 1, sentenceIndex: 0),
            .sentence(lessonId: "10", contentVersion: nil, sentenceIndex: 0),
            .sentence(lessonId: "10", contentVersion: 1, sentenceIndex: nil),
            .sentence(lessonId: "10", contentVersion: 101, sentenceIndex: 0),
            .sentence(lessonId: "10", contentVersion: 1, sentenceIndex: -1)
        ]
        for target in invalid {
            XCTAssertNotNil(target.validationMessage)
            model.open(target)
            await model.generate()
            XCTAssertNil(model.target)
            XCTAssertFalse(model.canGenerate)
        }
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testBothEntryTargetsSendOnlyTheirSourceAndSwitchClearsPreviousResults() async throws {
        let script = ExamplesModelScript([
            examplesModelCapability, examplesModelResult(cached: true), examplesModelResult(cached: false)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = ExamplesModel(service: examplesTestService(harness))
        await model.refreshCapability()
        model.open(.word(id: "9223372036854775806"))
        await model.generate()
        XCTAssertEqual(model.response?.cacheNotice, "已使用缓存，没有重复调用")

        let sentence = ExamplesTarget.sentence(lessonId: "10", contentVersion: 4, sentenceIndex: 0)
        model.open(sentence)
        XCTAssertNil(model.response, "切换到课文时不能显示上一个单词的例句或缓存标注")
        await model.generate()
        XCTAssertEqual(model.target, sentence)
        XCTAssertNil(model.response?.cacheNotice)
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts.count, 2)
        let wordBody = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(posts[0])) as? [String: String])
        XCTAssertEqual(wordBody, ["wordId": "9223372036854775806"])
        let sentenceBody = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(posts[1])) as? [String: Any])
        XCTAssertEqual(Set(sentenceBody.keys), Set(["lessonId", "contentVersion", "sentenceIndex"]))
        XCTAssertEqual(sentenceBody["lessonId"] as? String, "10")
        XCTAssertEqual(sentenceBody["contentVersion"] as? Int, 4)
        XCTAssertEqual(sentenceBody["sentenceIndex"] as? Int, 0)
    }

    func testCacheNoticeDependsOnServerFlagAndPreservesExamplesAndMessage() async throws {
        for cached in [false, true] {
            let script = ExamplesModelScript([examplesModelCapability, examplesModelResult(cached: cached)])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = ExamplesModel(service: examplesTestService(harness))
            await model.refreshCapability()
            model.open(.word(id: "7"))
            await model.generate()
            let response = try XCTUnwrap(model.response)
            XCTAssertEqual(response.status, "ready")
            XCTAssertEqual(response.message, "AI 生成的学习例句，请结合原文核对")
            XCTAssertEqual(response.examples, [
                AIExample(text: "I run every day.", translation: "我每天跑步。"),
                AIExample(text: "We run together.", translation: "我们一起跑步。")
            ])
            XCTAssertEqual(response.cacheNotice, cached ? "已使用缓存，没有重复调用" : nil)
            XCTAssertEqual(model.generateTitle, "再次获取例句")
            XCTAssertFalse(model.isGenerating)
        }
    }

    func testHTTPNetworkAndDecodingFailureAllowExplicitRetryOfSameTarget() async throws {
        let failures = [
            MockHTTPResponse(statusCode: 503, chunks: [Data(#"{"message":"请稍后再试"}"#.utf8)]),
            MockHTTPResponse(error: URLError(.notConnectedToInternet)),
            examplesModelJSON("{")
        ]
        for failure in failures {
            let script = ExamplesModelScript([examplesModelCapability, failure, examplesModelResult(cached: true)])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = ExamplesModel(service: examplesTestService(harness))
            await model.refreshCapability()
            let target = ExamplesTarget.sentence(lessonId: "10", contentVersion: 2, sentenceIndex: 5)
            model.open(target)
            await model.generate()
            XCTAssertNil(model.response)
            XCTAssertNotNil(model.generationError)
            XCTAssertFalse(model.isGenerating)
            XCTAssertTrue(model.canGenerate)
            XCTAssertEqual(model.generateTitle, "重试获取例句")
            XCTAssertEqual(harness.requests.count, 2, "网络层不能自行重发有副作用的 POST")
            await model.generate()
            XCTAssertNil(model.generationError)
            XCTAssertEqual(model.target, target)
            XCTAssertEqual(model.response?.status, "ready")
            XCTAssertEqual(model.response?.cacheNotice, "已使用缓存，没有重复调用")
            let posts = harness.requests.filter { $0.httpMethod == "POST" }
            XCTAssertEqual(posts.count, 2)
            let first = try JSONSerialization.jsonObject(with: requestBodyData(posts[0])) as? NSDictionary
            let retry = try JSONSerialization.jsonObject(with: requestBodyData(posts[1])) as? NSDictionary
            XCTAssertEqual(first, retry, "重试必须保留原始课文版本和句子索引")
        }
    }

    func testBusinessStatusesRemainVisibleAndCanRetry() async throws {
        for status in ["busy", "unavailable", "not_configured", "future_status"] {
            let script = ExamplesModelScript([
                examplesModelCapability,
                examplesModelJSON("""
                {"status":"\(status)","message":"服务端说明：\(status)","examples":[],"cached":false}
                """), examplesModelResult()
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = ExamplesModel(service: examplesTestService(harness))
            await model.refreshCapability()
            model.open(.word(id: "7"))
            await model.generate()
            XCTAssertEqual(model.response?.status, status)
            XCTAssertEqual(model.response?.message, "服务端说明：\(status)")
            XCTAssertNil(model.generationError, "业务状态不是传输错误，必须显示原始 status/message")
            XCTAssertNil(model.response?.cacheNotice)
            XCTAssertEqual(model.generateTitle, "重试获取例句")
            XCTAssertTrue(model.canGenerate)
            await model.generate()
            XCTAssertEqual(model.response?.status, "ready")
        }
    }

    func testInFlightGenerationBlocksDuplicateAndCallerCancellationAllowsRetry() async throws {
        let started = expectation(description: "例句 POST 已开始")
        let stopped = expectation(description: "取消调用者后网络已停止")
        let script = ExamplesModelScript([
            examplesModelCapability,
            MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() }),
            examplesModelResult()
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = ExamplesModel(service: examplesTestService(harness))
        await model.refreshCapability()
        model.open(.word(id: "7"))
        let task = Task { await model.generate() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isGenerating)
        XCTAssertFalse(model.canGenerate)
        XCTAssertEqual(model.generateTitle, "正在读取例句…")
        await model.generate()
        XCTAssertEqual(harness.requests.count, 2, "重复点击不能多发 POST")
        task.cancel()
        await task.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(model.isGenerating)
        XCTAssertNil(model.generationError, "主动取消不是失败弹窗")
        XCTAssertTrue(model.canGenerate)
        await model.generate()
        XCTAssertEqual(model.response?.status, "ready")
        XCTAssertEqual(harness.requests.count, 3)
    }

    func testChangingTargetCancelsOldRequestAndOnlyNewTargetGetsResults() async throws {
        let started = expectation(description: "旧版本请求已开始")
        let stopped = expectation(description: "旧版本网络已取消")
        let script = ExamplesModelScript([
            examplesModelCapability,
            MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() }),
            examplesModelResult()
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = ExamplesModel(service: examplesTestService(harness))
        await model.refreshCapability()
        model.open(.sentence(lessonId: "10", contentVersion: 1, sentenceIndex: 0))
        let old = Task { await model.generate() }
        await fulfillment(of: [started], timeout: 2)
        let newTarget = ExamplesTarget.sentence(lessonId: "10", contentVersion: 2, sentenceIndex: 1)
        model.open(newTarget)
        XCTAssertFalse(model.isGenerating)
        XCTAssertNil(model.response)
        await model.generate()
        await old.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(model.target, newTarget)
        XCTAssertEqual(model.response?.status, "ready")
        XCTAssertNil(model.generationError)
        XCTAssertFalse(model.isGenerating)
    }

    func testLeavingPageCancelsGenerationAndRequiresNewCapabilityCheck() async throws {
        let started = expectation(description: "离页前请求已开始")
        let stopped = expectation(description: "离页后连接已停止")
        let script = ExamplesModelScript([
            examplesModelCapability,
            MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = ExamplesModel(service: examplesTestService(harness))
        await model.refreshCapability()
        model.open(.word(id: "7"))
        let task = Task { await model.generate() }
        await fulfillment(of: [started], timeout: 2)
        model.deactivate()
        await task.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertNil(model.target)
        XCTAssertNil(model.response)
        XCTAssertNil(model.capability)
        XCTAssertNil(model.generationError)
        XCTAssertFalse(model.canOpen)
        XCTAssertFalse(model.isGenerating)
        await model.generate()
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testCapabilityCheckDeduplicatesAndCancellationDoesNotEnableEntry() async throws {
        let started = expectation(description: "能力查询已开始")
        let script = ExamplesModelScript([
            MockHTTPResponse(keepsConnectionOpen: true), examplesModelCapability
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let model = ExamplesModel(service: examplesTestService(harness))
        let task = Task { await model.refreshCapability() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isChecking)
        await model.refreshCapability()
        model.open(.word(id: "7"))
        await model.generate()
        XCTAssertEqual(harness.requests.count, 1)
        task.cancel()
        model.deactivate()
        await task.value
        XCTAssertFalse(model.isChecking)
        XCTAssertFalse(model.canOpen)
        XCTAssertNil(model.capabilityError)
        await model.refreshCapability()
        XCTAssertTrue(model.canOpen)
    }

    func testExampleReadingUsesOnlySelectedEnglishAndStopsOnClose() async throws {
        let script = ExamplesModelScript([examplesModelCapability, examplesModelResult()])
        let harness = try NetworkTestHarness(handler: script.handle)
        var groups: [ExamplesReadingGroup] = []
        let reading = TTSReadingModel(status: { true }) { text, started, _, _ in
            let group = ExamplesReadingGroup(text: text, started: started)
            groups.append(group)
            return group
        }
        let model = ExamplesModel(service: examplesTestService(harness), reading: reading)
        await model.refreshCapability()
        model.open(.word(id: "7"))
        await model.generate()
        model.readExample(at: 0)
        XCTAssertTrue(groups.isEmpty, "TTS 未配置时不能发起播放")
        await reading.refreshCapability()
        model.readExample(at: -1)
        model.readExample(at: 2)
        XCTAssertTrue(groups.isEmpty)
        model.readExample(at: 1)
        XCTAssertEqual(groups.map(\.text), ["We run together."])
        XCTAssertEqual(groups.first?.playCount, 1)
        XCTAssertEqual(reading.currentSentenceIndex, 1)
        XCTAssertTrue(reading.isReading)
        model.readExample(at: 0)
        XCTAssertEqual(groups.map(\.text), ["We run together.", "I run every day."])
        XCTAssertTrue(groups[0].disposed, "点另一条例句先停止旧的，不叠加播放")
        model.close()
        XCTAssertTrue(groups.allSatisfy(\.disposed))
        XCTAssertFalse(reading.isReading)
        XCTAssertNil(reading.currentSentenceIndex)
        XCTAssertFalse(reading.configured)
    }
}

/// 网络回调不在主线程执行，用锁保证每个请求只取走一份预设响应。
private final class ExamplesModelScript {
    private let lock = NSLock()
    private var responses: [MockHTTPResponse]

    init(_ responses: [MockHTTPResponse]) { self.responses = responses }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        lock.lock()
        defer { lock.unlock() }
        guard !responses.isEmpty else {
            XCTFail("出现未预期请求：\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            throw URLError(.badServerResponse)
        }
        return responses.removeFirst()
    }
}

private func examplesModelJSON(_ text: String) -> MockHTTPResponse {
    MockHTTPResponse(chunks: [Data(text.utf8)])
}

private let examplesModelCapability = examplesModelJSON(
    #"{"configured":true,"examplesAvailable":true,"message":"可用"}"#
)

private func examplesModelResult(cached: Bool = false) -> MockHTTPResponse {
    examplesModelJSON("""
    {"status":"ready","message":"AI 生成的学习例句，请结合原文核对","cached":\(cached),
    "examples":[{"text":"I run every day.","translation":"我每天跑步。"},
    {"text":"We run together.","translation":"我们一起跑步。"}]}
    """)
}

/// 假播放器只记录队列行为，不接触扬声器；用于证明单句复用和释放逻辑。
@MainActor
private final class ExamplesReadingGroup: TTSPlaybackGroup {
    let text: String
    let started: () -> Void
    private(set) var playCount = 0
    private(set) var disposed = false

    init(text: String, started: @escaping () -> Void) {
        self.text = text
        self.started = started
    }

    func play() {
        playCount += 1
        started()
    }

    func dispose() { disposed = true }
}

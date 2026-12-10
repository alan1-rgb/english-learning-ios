import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实 APIClient 和进程内 URLProtocol；测试数据不会发送到外部服务器。
@MainActor
final class TTSServiceTests: XCTestCase {
    func testStatusReturnsBothConfiguredValuesAndUsesAuthenticatedPath() async throws {
        for configured in [true, false] {
            let token = UUID().uuidString
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.url?.path, "/api/v1/tts/status")
                XCTAssertNil(request.url?.query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
                return MockHTTPResponse(chunks: [Data("{\"configured\":\(configured)}".utf8)])
            }
            let service = TTSService(client: makeClient(harness, token: token))
            // async 调用先求值，不能放进 XCTAssertEqual 的同步 autoclosure。
            let result = try await service.status()
            XCTAssertEqual(result, configured)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testSpeechPostsOnlyTextAndDeliversFinalPartialChunk() async throws {
        let text = "Hello & welcome? 中文 / private text"
        let token = UUID().uuidString
        let bytes = Data(repeating: 7, count: 4_096 + 37)
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/v1/tts/speech")
            XCTAssertNil(request.url?.query)
            XCTAssertNil(request.url?.fragment)
            XCTAssertFalse(request.url?.absoluteString.contains("private") ?? true)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "audio/mpeg, audio/wav")
            XCTAssertEqual(request.timeoutInterval, 35, "客户端时限必须高于后端 Fish 30 秒总时限")
            // 同时检查键集合和值，防止把 voice、URL 或提供商配置混进公开协议。
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String])
            XCTAssertEqual(body, ["text": text])
            return MockHTTPResponse(headers: ["Content-Type": "audio/mpeg"], chunks: [bytes])
        }
        let audio = ServiceTestAudio()
        let client = makeClient(harness, token: token)
        try await client.streamSpeech(text: text) { data in try await audio.append(data) }
        XCTAssertEqual(audio.chunks.map(\.count), [4_096, 37])
        XCTAssertEqual(audio.chunks.reduce(into: Data()) { $0.append($1) }, bytes)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testMultipleChunksReachAudioBeforeEOFAndDisposeCancelsNetwork() async throws {
        let received = expectation(description: "EOF 前播放器收到三块音频")
        received.expectedFulfillmentCount = 3
        let stopped = expectation(description: "停止朗读取消 URLProtocol 连接")
        let blocks = [UInt8(1), 2, 3].map { Data(repeating: $0, count: 4_096) }
        let harness = try NetworkTestHarness { _ in
            // 故意不发 EOF；如果实现先缓存整段音频，received 就永远无法满足。
            MockHTTPResponse(headers: ["Content-Type": "audio/mpeg"], chunks: blocks,
                             keepsConnectionOpen: true, onStop: { stopped.fulfill() })
        }
        let client = makeClient(harness)
        let audio = ServiceTestAudio()
        audio.onAppend = { _ in received.fulfill() }
        var doneCount = 0
        var failureCount = 0
        let group = TTSNetworkGroup(audio: audio,
                                    stream: { receive in try await client.streamSpeech(text: "One.", receive: receive) },
                                    started: {}, done: { doneCount += 1 }, failed: { failureCount += 1 })
        defer { group.dispose() }
        await fulfillment(of: [received], timeout: 2)
        XCTAssertEqual(audio.chunks, blocks)
        XCTAssertEqual(audio.playCount, 0)
        XCTAssertEqual(audio.finishCount, 0)
        XCTAssertEqual(doneCount, 0)

        group.dispose()
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(audio.disposeCount, 1)
        XCTAssertEqual(failureCount, 0, "主动停止不应显示网络失败")
        XCTAssertEqual(doneCount, 0)
    }

    func testUnauthorizedReportsOriginalIdentityBeforeOpenResponseEnds() async throws {
        let notified = expectation(description: "收到 401 身份通知")
        let stopped = expectation(description: "拒绝 401 后关闭未结束的响应")
        let token = UUID().uuidString
        let context = SessionContext()
        let identifier = context.identifier
        let center = NotificationCenter()
        let observer = center.addObserver(forName: .apiUnauthorized, object: nil, queue: nil) { notification in
            let identity = notification.object as? UnauthorizedRequest
            XCTAssertEqual(identity?.authorization, "Bearer \(token)")
            XCTAssertEqual(identity?.sessionIdentifier, identifier)
            XCTAssertEqual(identity?.isLoginRequest, false)
            notified.fulfill()
        }
        defer { center.removeObserver(observer) }
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(statusCode: 401, keepsConnectionOpen: true, onStop: { stopped.fulfill() })
        }
        let client = makeClient(harness, token: token, center: center, context: context)
        do {
            try await client.streamSpeech(text: "Secret sentence.") { _ in XCTFail("401 正文不能交给播放器") }
            XCTFail("401 必须抛出错误")
        } catch APIError.http(let status, _, _) {
            XCTAssertEqual(status, 401)
        } catch { XCTFail("错误类型不符：\(error)") }
        await fulfillment(of: [notified, stopped], timeout: 2)
    }

    func testNonAudioEmptyAudioAndHTTPFailuresNeverReachDecoder() async throws {
        let cases: [(MockHTTPResponse, Int?)] = [
            (MockHTTPResponse(headers: ["Content-Type": "application/json"], chunks: [Data("{}".utf8)]), nil),
            (MockHTTPResponse(headers: ["Content-Type": "text/html"], chunks: [Data("error".utf8)]), nil),
            (MockHTTPResponse(headers: ["Content-Type": "audio/mpeg"]), nil),
            (MockHTTPResponse(headers: ["Content-Type": "audio/wav"]), nil),
            (MockHTTPResponse(statusCode: 503, headers: ["Content-Type": "audio/mpeg"],
                              chunks: [Data(repeating: 1, count: 4_096)]), 503)
        ]
        for (response, expectedStatus) in cases {
            let harness = try NetworkTestHarness { _ in response }
            let client = makeClient(harness)
            do {
                try await client.streamSpeech(text: "One.") { _ in XCTFail("无效响应不能进入音频解码器") }
                XCTFail("无效响应必须失败")
            } catch APIError.invalidResponse {
                XCTAssertNil(expectedStatus)
            } catch APIError.http(let status, _, _) {
                XCTAssertEqual(status, expectedStatus)
            } catch { XCTFail("错误类型不符：\(error)") }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testWAVResponseIsAccepted() async throws {
        let bytes = Data([0x52, 0x49, 0x46, 0x46])
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "audio/wav"], chunks: [bytes])
        }
        let audio = ServiceTestAudio()
        try await makeClient(harness).streamSpeech(text: "Wave.") { data in try await audio.append(data) }
        XCTAssertEqual(audio.chunks, [bytes])
    }

    func testOldSessionCannotRequestStatusOrSpeechWithNewToken() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: UUID().uuidString)
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧身份应在建立网络请求前被拒绝")
            return MockHTTPResponse(statusCode: 500)
        }
        let client = APIClient(tokenStore: store, session: harness.session, baseURL: origin(harness),
                               notificationCenter: NotificationCenter(), sessionContext: context).scopedToCurrentSession()
        context.advance()
        await store.setToken(UUID().uuidString)
        do {
            _ = try await TTSService(client: client).status()
            XCTFail("旧能力查询必须取消")
        } catch is CancellationError {} catch { XCTFail("错误类型不符：\(error)") }
        do {
            try await client.streamSpeech(text: "Old account.") { _ in XCTFail("不能接收旧身份音频") }
            XCTFail("旧合成请求必须取消")
        } catch is CancellationError {} catch { XCTFail("错误类型不符：\(error)") }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    /// harness 默认自带 /api/v1，而 TTS 路径也带此前缀；传入 origin 才能检测重复拼接错误。
    private func origin(_ harness: NetworkTestHarness) -> URL {
        harness.baseURL.deletingLastPathComponent().deletingLastPathComponent()
    }

    private func makeClient(_ harness: NetworkTestHarness, token: String = UUID().uuidString,
                            center: NotificationCenter = NotificationCenter(),
                            context: SessionContext = SessionContext()) -> APIClient {
        APIClient(tokenStore: InMemoryTokenStore(token: token), session: harness.session,
                  baseURL: origin(harness), notificationCenter: center, sessionContext: context)
    }
}

/// 把下载和播放器事件分开控制，避免以真实扬声器状态或等待固定时长判断测试结果。
@MainActor
final class TTSNetworkGroupTests: XCTestCase {
    func testConstructionDownloadsButOnlyPlayOpensAudioAndOnlyPlaybackCompletionCallsDone() async {
        let appended = expectation(description: "构造后立即下载")
        let finished = expectation(description: "EOF 只关闭音频输入")
        let eof = ServiceTestGate()
        let audio = ServiceTestAudio()
        audio.onAppend = { _ in appended.fulfill() }
        audio.onFinish = { finished.fulfill() }
        var startedCount = 0
        var doneCount = 0
        let group = TTSNetworkGroup(audio: audio, stream: { receive in
            try await receive(Data([1, 2, 3]))
            try await eof.wait()
        }, started: { startedCount += 1 }, done: { doneCount += 1 }, failed: { XCTFail("正常流不能失败") })
        defer { group.dispose() }
        await fulfillment(of: [appended], timeout: 2)
        XCTAssertEqual(audio.playCount, 0)
        // 下载阶段即使假播放器误报开始或完成，组也必须守住 play 闸门。
        audio.onStarted?()
        audio.onFinished?()
        XCTAssertEqual(startedCount, 0)
        XCTAssertEqual(doneCount, 0)
        await eof.release()
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertEqual(audio.finishCount, 1)
        XCTAssertEqual(doneCount, 0, "网络 EOF 不是声音播完")
        XCTAssertEqual(audio.playCount, 0)

        group.play()
        group.play()
        XCTAssertEqual(audio.playCount, 1)
        XCTAssertEqual(startedCount, 0, "请求播放也不能冒充真正开始出声")
        audio.onStarted?()
        XCTAssertEqual(startedCount, 1)
        XCTAssertEqual(doneCount, 0)
        audio.onFinished?()
        XCTAssertEqual(doneCount, 1)
    }

    func testDisposeCancelsAppendBackpressureAndIgnoresSavedLateCallbacks() async {
        let waiting = expectation(description: "播放器正在等待消费字节")
        let cancelled = expectation(description: "取消挂起的播放器消费")
        let exited = expectation(description: "下载任务从挂起点退出")
        let gate = ServiceTestGate(entered: waiting, cancelled: cancelled)
        let audio = ServiceTestAudio()
        audio.appendGate = gate
        var callbackCount = 0
        let group = TTSNetworkGroup(audio: audio, stream: { receive in
            defer { exited.fulfill() }
            try await receive(Data([1]))
        }, started: { callbackCount += 1 }, done: { callbackCount += 1 }, failed: { callbackCount += 1 })
        let lateStarted = audio.onStarted
        let lateFinished = audio.onFinished
        let lateFailure = audio.onFailure
        group.play()
        await fulfillment(of: [waiting], timeout: 2)
        group.dispose()
        group.dispose()
        group.play()
        await fulfillment(of: [cancelled, exited], timeout: 2)
        lateStarted?()
        lateFinished?()
        lateFailure?()
        XCTAssertEqual(audio.disposeCount, 1)
        XCTAssertEqual(audio.playCount, 1)
        XCTAssertEqual(audio.finishCount, 0)
        XCTAssertEqual(callbackCount, 0)
    }

    func testStreamFailureDisposesAndReportsOnlyOnce() async {
        let failed = expectation(description: "网络错误停止当前组")
        let audio = ServiceTestAudio()
        var failureCount = 0
        let group = TTSNetworkGroup(audio: audio, stream: { _ in throw URLError(.networkConnectionLost) },
                                    started: { XCTFail("失败流不能开始播放") },
                                    done: { XCTFail("失败流不能算完成") }, failed: {
            failureCount += 1
            failed.fulfill()
        })
        let lateFailure = audio.onFailure
        await fulfillment(of: [failed], timeout: 2)
        lateFailure?()
        group.play()
        group.dispose()
        XCTAssertEqual(failureCount, 1)
        XCTAssertEqual(audio.disposeCount, 1)
        XCTAssertEqual(audio.playCount, 0)
    }

    func testAppendAndFinishErrorsDisposeAudio() async {
        for failsOnAppend in [true, false] {
            let failed = expectation(description: "播放器消费或结束输入失败")
            let audio = ServiceTestAudio()
            if failsOnAppend { audio.appendError = URLError(.cannotDecodeContentData) }
            else { audio.finishError = URLError(.cannotDecodeContentData) }
            let group = TTSNetworkGroup(audio: audio, stream: { receive in try await receive(Data([1])) },
                                        started: {}, done: { XCTFail("解码错误不能算完成") },
                                        failed: { failed.fulfill() })
            await fulfillment(of: [failed], timeout: 2)
            XCTAssertEqual(audio.disposeCount, 1)
            XCTAssertEqual(audio.finishCount, failsOnAppend ? 0 : 1)
            group.dispose()
        }
    }

    func testAudioFailureCancelsWaitingNetworkAndRejectsLateEvents() async {
        let waiting = expectation(description: "网络等待后续音频")
        let cancelled = expectation(description: "播放器报错取消网络等待")
        let failed = expectation(description: "向页面报告播放器错误")
        let gate = ServiceTestGate(entered: waiting, cancelled: cancelled)
        let audio = ServiceTestAudio()
        var failureCount = 0
        let group = TTSNetworkGroup(audio: audio, stream: { _ in try await gate.wait() },
                                    started: { XCTFail("报错后不能开始") }, done: { XCTFail("报错后不能完成") },
                                    failed: { failureCount += 1; failed.fulfill() })
        let lateStarted = audio.onStarted
        let lateFinished = audio.onFinished
        let lateFailure = audio.onFailure
        group.play()
        await fulfillment(of: [waiting], timeout: 2)
        audio.onFailure?()
        await fulfillment(of: [failed, cancelled], timeout: 2)
        lateStarted?()
        lateFinished?()
        lateFailure?()
        XCTAssertEqual(failureCount, 1)
        XCTAssertEqual(audio.disposeCount, 1)
        group.dispose()
    }

    /// 网络组必须把真实错误送进回落策略；只测试枚举转换无法发现回调途中丢失类别。
    func testDiagnosedNetworkFailurePreservesCategoryAndDoesNotCallLegacyCallback() async {
        let cases: [(Error, TTSFailure)] = [
            (APIError.http(statusCode: 401, code: nil, message: nil), .unauthorized),
            (APIError.http(statusCode: 503, code: nil, message: nil), .service),
            (APIError.network(URLError(.timedOut)), .timeout),
            (APIError.network(URLError(.notConnectedToInternet)), .network),
            (APIError.invalidResponse, .audio),
            (CancellationError(), .cancelled)
        ]
        for (error, expected) in cases {
            let reported = expectation(description: "保留错误分类 \(expected)")
            let audio = ServiceTestAudio()
            let group = TTSNetworkGroup(audio: audio, stream: { _ in throw error },
                                        started: {}, done: { XCTFail("失败不能算播完") },
                                        failed: { XCTFail("不能重复调用旧失败入口") },
                                        diagnosedFailure: { failure in
                XCTAssertEqual(failure, expected)
                reported.fulfill()
            })
            await fulfillment(of: [reported], timeout: 2)
            XCTAssertEqual(audio.disposeCount, 1)
            group.dispose()
        }
    }

    func testInjectedTimeoutStopsAudioAndCancelsWaitingNetwork() async {
        let waiting = expectation(description: "慢网络已进入等待")
        let cancelled = expectation(description: "超时取消下载")
        let failed = expectation(description: "超时通知页面")
        let gate = ServiceTestGate(entered: waiting, cancelled: cancelled)
        let audio = ServiceTestAudio()
        let group = TTSNetworkGroup(audio: audio, stream: { _ in try await gate.wait() },
                                    started: {}, done: { XCTFail("超时不能算播放完成") },
                                    failed: { failed.fulfill() }, timeoutNanoseconds: 10_000_000)
        // 只缩短被测对象的真实超时；测试本身等事件，不用 sleep 猜调度顺序。
        await fulfillment(of: [waiting, failed, cancelled], timeout: 2)
        XCTAssertEqual(audio.disposeCount, 1)
        XCTAssertEqual(audio.finishCount, 0)
        group.play()
        XCTAssertEqual(audio.playCount, 0)
        group.dispose()
    }
}

/// 假播放器只记录调用；开始和完成必须由测试显式触发，避免偷偷把 EOF 当成 done。
@MainActor
private final class ServiceTestAudio: TTSStreamingAudio {
    var onStarted: (() -> Void)?
    var onFinished: (() -> Void)?
    var onFailure: (() -> Void)?
    var onAppend: ((Data) -> Void)?
    var onFinish: (() -> Void)?
    var appendGate: ServiceTestGate?
    var appendError: Error?
    var finishError: Error?
    private(set) var chunks: [Data] = []
    private(set) var playCount = 0
    private(set) var finishCount = 0
    private(set) var disposeCount = 0

    func append(_ data: Data) async throws {
        chunks.append(data)
        onAppend?(data)
        if let error = appendError { throw error }
        if let gate = appendGate { try await gate.wait() }
    }

    func finish() async throws {
        finishCount += 1
        if let error = finishError { throw error }
        onFinish?()
    }

    func play() { playCount += 1 }

    func dispose() {
        disposeCount += 1
        onStarted = nil
        onFinished = nil
        onFailure = nil
    }
}

/// 单次等待闸门：显式 release 表示 EOF，任务取消则抛 CancellationError。
/// 结果先保存再恢复 continuation，所以取消先到、等待后到也不会漏掉通知或重复恢复。
private actor ServiceTestGate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var result: Result<Void, Error>?
    private let entered: XCTestExpectation?
    private let cancelled: XCTestExpectation?

    init(entered: XCTestExpectation? = nil, cancelled: XCTestExpectation? = nil) {
        self.entered = entered
        self.cancelled = cancelled
    }

    func wait() async throws {
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if let result = result { continuation.resume(with: result) }
                else { self.continuation = continuation }
                entered?.fulfill()
            }
        }, onCancel: {
            Task { await self.cancel() }
        })
    }

    func release() {
        // Void() 与空元组等价，使用初始化表达式也兼容本地辅助语法解析器。
        resolve(.success(Void()))
    }

    private func cancel() {
        guard result == nil else { return }
        resolve(.failure(CancellationError()))
        cancelled?.fulfill()
    }

    private func resolve(_ result: Result<Void, Error>) {
        guard self.result == nil else { return }
        self.result = result
        let waiting = continuation
        continuation = nil
        waiting?.resume(with: result)
    }
}

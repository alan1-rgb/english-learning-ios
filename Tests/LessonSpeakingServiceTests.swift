import Foundation
import XCTest
@testable import EnglishLearning

/// 这些测试只替换网络传输层，仍调用真实服务和 APIClient，因而可以发现路径、鉴权、
/// multipart 编码和 JSON 解码之间的契约错误；每个 harness 使用独立域名，避免串扰。
@MainActor
final class LessonSpeakingServiceTests: XCTestCase {
    func testCapabilitiesDecodesAvailableAndUnavailableWithoutLosingLimits() async throws {
        for available in [true, false] {
            let harness = try NetworkTestHarness { request in
                try assertSpeakingRequest(request, method: "GET", path: "/api/v1/speaking/capabilities")
                XCTAssertNil(request.httpBody)
                XCTAssertNil(request.httpBodyStream)
                return MockHTTPResponse(chunks: [Data("""
                    {"transcriptionAvailable":\(available),"maxRecordingBytes":10485760,
                     "maxDurationMs":120000,"scoringMethod":"WORD_EDIT_DISTANCE_V1",
                     "scoreNotice":"仅比较转写文本与参考句的词序，不是发音评分"}
                    """.utf8)])
            }
            // await 先得到普通值再传给 XCTAssert，避免把异步表达式放进同步 autoclosure。
            let capabilities = try await speakingTestService(harness).capabilities()
            XCTAssertEqual(capabilities.transcriptionAvailable, available)
            XCTAssertEqual(capabilities.maxRecordingBytes, 10 * 1_024 * 1_024)
            XCTAssertEqual(capabilities.maxDurationMs, 120_000)
            XCTAssertEqual(capabilities.scoringMethod, "WORD_EDIT_DISTANCE_V1")
            XCTAssertEqual(capabilities.scoreNotice, "仅比较转写文本与参考句的词序，不是发音评分")
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testCapabilitiesHTTPFailuresRemainErrorsInsteadOfUnavailable() async throws {
        for status in [401, 403, 500, 503] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(statusCode: status, chunks: [Data(
                    #"{"code":"SPEAKING_ERROR","message":"服务暂不可用"}"#.utf8
                )])
            }
            do {
                _ = try await speakingTestService(harness).capabilities()
                XCTFail("HTTP \(status) 必须抛错，不能伪装成 transcriptionAvailable=false")
            } catch APIError.http(let actual, let code, let message) {
                XCTAssertEqual(actual, status)
                XCTAssertEqual(code, "SPEAKING_ERROR")
                XCTAssertEqual(message, "服务暂不可用")
            }
            XCTAssertEqual(harness.requests.count, 1, "HTTP 失败不得隐式重试")
        }
    }

    func testUploadHasExactMultipartBytesSafeFilenameAndDecodes201() async throws {
        // 包含 NUL、非法 UTF-8 和 CRLF，能发现把音频转成字符串再编码造成的损坏。
        let audio = Data([0x00, 0xFF, 0xFE, 0x0D, 0x0A, 0x80, 0x41, 0x00])
        let fileURL = try speakingTemporaryFile(audio, name: "私密录音\";\r\nX-Injected=yes.m4a")
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let key = UUID()
        let harness = try NetworkTestHarness { request in
            try assertSpeakingRequest(request, method: "POST", path: "/api/v1/lessons/10/recordings")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
            // 直接比较整个 Data，同时限定字段数、CRLF、音频 MIME、文件名和结束边界。
            // 多出参考句、路径、snake_case 字段或缺少最后的 CRLF 都会导致比较失败。
            try assertSpeakingMultipart(request, audio: audio, version: 3, index: 1, duration: 1_500)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Injected"))
            return MockHTTPResponse(statusCode: 201, chunks: [try speakingRecordingData(
                id: "9007199254740993", sizeBytes: audio.count
            )])
        }
        // 在临时 session 中预置同域 cookie，证明“不发送 cookie”不是因为 cookie 仓库恰好为空。
        let storage = try XCTUnwrap(harness.session.configuration.httpCookieStorage)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .domain: try XCTUnwrap(harness.baseURL.host), .path: "/",
            .name: "web-session", .value: "must-not-be-sent", .secure: "TRUE"
        ]))
        storage.setCookie(cookie)
        defer { storage.deleteCookie(cookie) }
        XCTAssertTrue((storage.cookies(for: harness.baseURL) ?? []).contains { $0.name == "web-session" })

        let recording = try await speakingTestService(harness).upload(
            lessonId: "10", target: SpeakingTarget(contentVersion: 3, sentenceIndex: 1, text: "不能上传的参考句"),
            fileURL: fileURL, durationMs: 1_500, idempotencyKey: key
        )
        XCTAssertEqual(recording.id, "9007199254740993")
        XCTAssertEqual(recording.lessonId, "10")
        XCTAssertEqual(recording.contentVersion, 3)
        XCTAssertEqual(recording.sentenceIndex, 1)
        XCTAssertEqual(recording.expectedText, "Hello, world.")
        XCTAssertEqual(recording.mediaUrl, "/api/v1/media/9007199254740993/content")
        XCTAssertEqual(recording.contentType, "audio/mp4")
        XCTAssertEqual(recording.sizeBytes, audio.count)
        XCTAssertEqual(recording.durationMs, 1_500)
        XCTAssertEqual(recording.selfRating, 4)
        XCTAssertNil(recording.transcript)
        XCTAssertNil(recording.score)
        XCTAssertEqual(recording.status, "UPLOADED")
        XCTAssertEqual(recording.scoringMethod, "WORD_EDIT_DISTANCE_V1")
        XCTAssertEqual(recording.scoreNotice, "仅比较转写文本与参考句的词序，不是发音评分")
        XCTAssertEqual(recording.createdAt, "2026-12-06T12:00:00.123Z")
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testExplicitUploadRetryReusesIdempotencyKeyAndPreservesLocalFile() async throws {
        let audio = Data([0x00, 0x01, 0x80, 0xFF])
        let fileURL = try speakingTemporaryFile(audio)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let key = UUID()
        // URLProtocol 的回调不保证在主线程执行；用锁保护计数，不让重试夹具产生数据竞争。
        let lock = NSLock()
        var attempts = 0
        let harness = try NetworkTestHarness { request in
            try assertSpeakingRequest(request, method: "POST", path: "/api/v1/lessons/10/recordings")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
            try assertSpeakingMultipart(request, audio: audio, version: 3, index: 1, duration: 1_500)
            lock.lock()
            attempts += 1
            let attempt = attempts
            lock.unlock()
            if attempt == 1 { return MockHTTPResponse(statusCode: 503) }
            return MockHTTPResponse(statusCode: 201, chunks: [try speakingRecordingData()])
        }
        let service = speakingTestService(harness)
        let target = SpeakingTarget(contentVersion: 3, sentenceIndex: 1, text: "Hello, world.")
        do {
            _ = try await service.upload(lessonId: "10", target: target, fileURL: fileURL,
                                         durationMs: 1_500, idempotencyKey: key)
            XCTFail("第一次上传应返回 HTTP 503")
        } catch APIError.http(let status, _, _) {
            XCTAssertEqual(status, 503)
        }
        XCTAssertEqual(harness.requests.count, 1, "必须由调用方明确重试，APIClient 不得自动重复 POST")
        let retainedAudio = try Data(contentsOf: fileURL)
        XCTAssertEqual(retainedAudio, audio, "失败不能删除或改写本地录音，用户还需要重试")

        let recording = try await service.upload(lessonId: "10", target: target, fileURL: fileURL,
                                                  durationMs: 1_500, idempotencyKey: key)
        XCTAssertEqual(recording.id, "99")
        XCTAssertEqual(harness.requests.count, 2)
        XCTAssertEqual(harness.requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key") },
                       [key.uuidString, key.uuidString])
        let audioAfterRetry = try Data(contentsOf: fileURL)
        XCTAssertEqual(audioAfterRetry, audio)
    }

    func testUploadTransportFailureAlsoPreservesLocalFile() async throws {
        let audio = Data([0x12, 0x00, 0xFF])
        let fileURL = try speakingTemporaryFile(audio)
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let harness = try NetworkTestHarness { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await speakingTestService(harness).upload(
                lessonId: "10", target: SpeakingTarget(contentVersion: 1, sentenceIndex: 0, text: "Hello."),
                fileURL: fileURL, durationMs: 1, idempotencyKey: UUID()
            )
            XCTFail("断网时上传必须失败")
        } catch APIError.network(let error) {
            XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        }
        let retainedAudio = try Data(contentsOf: fileURL)
        XCTAssertEqual(retainedAudio, audio)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testTranscribeUsesBodylessPOSTWith90SecondTimeoutAndDecodesAllStatuses() async throws {
        // 各状态都检查 null；另加 COMPLETED 的真实值、空字符串和零分，避免把 0 当成缺失。
        // 两个可空字段也分别置空，确保解码没有错误地要求它们必须同时存在或同时缺失。
        let cases: [(status: String, transcript: String?, score: Double?)] = [
            ("COMPLETED", "Hello, 世界.", 87.5), ("COMPLETED", "", 0),
            ("COMPLETED", "Hello.", nil), ("COMPLETED", nil, 75),
            ("COMPLETED", nil, nil), ("PROCESSING", nil, nil),
            ("FAILED", nil, nil), ("UNAVAILABLE", nil, nil)
        ]
        for item in cases {
            let harness = try NetworkTestHarness { request in
                try assertSpeakingRequest(request, method: "POST", path: "/api/v1/recordings/99/transcription")
                XCTAssertEqual(request.timeoutInterval, 90)
                XCTAssertNil(request.httpBody, "转写不提交空 JSON 或重复上传音频")
                XCTAssertNil(request.httpBodyStream)
                XCTAssertNil(request.value(forHTTPHeaderField: "Content-Type"))
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                return MockHTTPResponse(chunks: [try speakingRecordingData(
                    status: item.status, transcript: item.transcript, score: item.score
                )])
            }
            let recording = try await speakingTestService(harness).transcribe(recordingId: "99")
            XCTAssertEqual(recording.id, "99")
            XCTAssertEqual(recording.status, item.status)
            XCTAssertEqual(recording.transcript, item.transcript)
            XCTAssertEqual(recording.score, item.score)
            XCTAssertEqual(recording.contentVersion, 3)
            XCTAssertEqual(recording.sentenceIndex, 1)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testTranscribeHTTPFailureIsNotDecodedAsFailedRecordingOrRetried() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 502) }
        do {
            _ = try await speakingTestService(harness).transcribe(recordingId: "99")
            XCTFail("HTTP 错误和响应中的 FAILED 状态是两件事，前者必须抛出 APIError")
        } catch APIError.http(let status, _, _) {
            XCTAssertEqual(status, 502)
        }
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testRecordingsKeepLargeStringIDsAndEachVersionSentenceAssociation() async throws {
        // 这些 ID 超过 Double 能精确表示的整数范围，先转数字再转字符串会丢失精度。
        let lessonID = "9223372036854775807"
        let first = try speakingRecordingData(id: "9007199254740993", lessonID: lessonID,
                                             version: 2, index: 0, status: "COMPLETED", transcript: "Hello.", score: 100)
        let second = try speakingRecordingData(id: "9223372036854775806", lessonID: lessonID,
                                              version: 3, index: 199, selfRating: nil)
        var response = Data("[".utf8)
        response.append(first)
        response.append(Data(",".utf8))
        response.append(second)
        response.append(Data("]".utf8))
        let harness = try NetworkTestHarness { request in
            try assertSpeakingRequest(request, method: "GET", path: "/api/v1/lessons/\(lessonID)/recordings")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            return MockHTTPResponse(chunks: [response])
        }
        let recordings = try await speakingTestService(harness).recordings(lessonId: lessonID)
        XCTAssertEqual(recordings.map(\.id), ["9007199254740993", "9223372036854775806"])
        XCTAssertEqual(recordings.map(\.lessonId), [lessonID, lessonID])
        XCTAssertEqual(recordings.map(\.contentVersion), [2, 3])
        XCTAssertEqual(recordings.map(\.sentenceIndex), [0, 199])
        XCTAssertEqual(recordings.first?.transcript, "Hello.")
        XCTAssertEqual(recordings.first?.score, 100)
        let last = try XCTUnwrap(recordings.last)
        XCTAssertNil(last.transcript)
        XCTAssertNil(last.score)
        XCTAssertNil(last.selfRating)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testEmptyRecordingListDecodesAsEmptyArray() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [Data("[]".utf8)]) }
        let recordings = try await speakingTestService(harness).recordings(lessonId: "10")
        XCTAssertTrue(recordings.isEmpty)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testInvalidIDsAreRejectedBeforeAnyNetworkRequest() async throws {
        let fileURL = try speakingTemporaryFile(Data([0x01]))
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法 ID 不应到达网络层")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = speakingTestService(harness)
        let target = SpeakingTarget(contentVersion: 1, sentenceIndex: 0, text: "Hello.")
        // 同时覆盖空值、非正数、溢出、Unicode 数字和 URL 注入，三个 ID 入口都要检查。
        for id in ["", "0", "-1", "+1", "1.0", " 1", "1\n", "１２", "١", "../1", "1?token=x",
                   "1/2", "1#fragment", "9223372036854775808"] {
            await assertSpeakingInvalidRequest("列表 ID：\(id)") {
                _ = try await service.recordings(lessonId: id)
            }
            await assertSpeakingInvalidRequest("上传 ID：\(id)") {
                _ = try await service.upload(lessonId: id, target: target, fileURL: fileURL,
                                             durationMs: 1, idempotencyKey: UUID())
            }
            await assertSpeakingInvalidRequest("转写 ID：\(id)") {
                _ = try await service.transcribe(recordingId: id)
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testInvalidDurationVersionAndIndexAreRejectedBeforeNetwork() async throws {
        let fileURL = try speakingTemporaryFile(Data([0x01]))
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let harness = try NetworkTestHarness { _ in
            XCTFail("无效录音参数不应发出上传请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = speakingTestService(harness)
        // 每行只破坏一个参数，确保不会因另一个错误提前返回而漏测某条校验规则。
        let invalid: [(version: Int, index: Int, duration: Int)] = [
            (0, 0, 1), (-1, 0, 1), (101, 0, 1),
            (1, -1, 1), (1, 200, 1),
            (1, 0, -1), (1, 0, 0), (1, 0, 120_001)
        ]
        for item in invalid {
            await assertSpeakingInvalidRequest("version=\(item.version), index=\(item.index), duration=\(item.duration)") {
                _ = try await service.upload(
                    lessonId: "10", target: SpeakingTarget(contentVersion: item.version, sentenceIndex: item.index, text: "Hello."),
                    fileURL: fileURL, durationMs: item.duration, idempotencyKey: UUID()
                )
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testEmptyAndOversizedFilesAreRejectedBeforeNetworkAndRetained() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("空文件和超过 10 MiB 的文件不能上传")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = speakingTestService(harness)
        // 用协议规定的常量而不是生产代码的 maximumBytes，防止实现改错上限时测试跟着改错。
        for size in [0, 10 * 1_024 * 1_024 + 1] {
            let audio = Data(repeating: 0xA5, count: size)
            let fileURL = try speakingTemporaryFile(audio)
            defer { try? FileManager.default.removeItem(at: fileURL) }
            await assertSpeakingInvalidRequest("文件大小：\(size)") {
                _ = try await service.upload(
                    lessonId: "10", target: SpeakingTarget(contentVersion: 1, sentenceIndex: 0, text: "Hello."),
                    fileURL: fileURL, durationMs: 1, idempotencyKey: UUID()
                )
            }
            let retainedAudio = try Data(contentsOf: fileURL)
            XCTAssertEqual(retainedAudio, audio, "校验失败也不能破坏用户的原文件")
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testNonFileURLIsRejectedBeforeNetwork() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("远程 URL 不能当成本地录音上传")
            return MockHTTPResponse(statusCode: 500)
        }
        let remoteURL = try XCTUnwrap(URL(string: "https://example.invalid/recording.m4a"))
        let service = speakingTestService(harness)
        await assertSpeakingInvalidRequest("必须是 file URL") {
            _ = try await service.upload(
                lessonId: "10", target: SpeakingTarget(contentVersion: 1, sentenceIndex: 0, text: "Hello."),
                fileURL: remoteURL, durationMs: 1, idempotencyKey: UUID()
            )
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testInclusiveUploadLimitsAcceptMinimumAndMaximumValues() async throws {
        // 配对检查允许区间两端，防止只有“越界会失败”却没有发现边界值也被误拒绝。
        let cases = [(size: 1, version: 1, index: 0, duration: 1),
                     (size: 10 * 1_024 * 1_024, version: 100, index: 199, duration: 120_000)]
        for item in cases {
            let audio = Data(repeating: 0xA5, count: item.size)
            let fileURL = try speakingTemporaryFile(audio)
            defer { try? FileManager.default.removeItem(at: fileURL) }
            let harness = try NetworkTestHarness { request in
                try assertSpeakingMultipart(request, audio: audio, version: item.version,
                                            index: item.index, duration: item.duration)
                return MockHTTPResponse(statusCode: 201, chunks: [try speakingRecordingData(
                    version: item.version, index: item.index, sizeBytes: item.size, duration: item.duration
                )])
            }
            let recording = try await speakingTestService(harness).upload(
                lessonId: "10", target: SpeakingTarget(contentVersion: item.version, sentenceIndex: item.index, text: "Hello."),
                fileURL: fileURL, durationMs: item.duration, idempotencyKey: UUID()
            )
            XCTAssertEqual(recording.sizeBytes, item.size)
            XCTAssertEqual(recording.durationMs, item.duration)
            XCTAssertEqual(recording.contentVersion, item.version)
            XCTAssertEqual(recording.sentenceIndex, item.index)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testSessionSwitchBlocksAllOldServiceEndpointsBeforeNetwork() async throws {
        let fileURL = try speakingTemporaryFile(Data([0x01]))
        defer { try? FileManager.default.removeItem(at: fileURL) }
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "old-account-token")
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧服务不能携带新账号凭据发起任何请求")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = speakingTestService(harness, context: context, tokenStore: store)
        context.advance()
        await store.setToken("new-account-token")
        let operations: [() async throws -> Void] = [
            { _ = try await service.capabilities() },
            { _ = try await service.recordings(lessonId: "10") },
            { _ = try await service.upload(
                lessonId: "10", target: SpeakingTarget(contentVersion: 1, sentenceIndex: 0, text: "Hello."),
                fileURL: fileURL, durationMs: 1, idempotencyKey: UUID()
            ) },
            { _ = try await service.transcribe(recordingId: "99") }
        ]
        for operation in operations {
            do {
                try await operation()
                XCTFail("会话切换后应取消旧请求")
            } catch is CancellationError { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
        let retainedAudio = try Data(contentsOf: fileURL)
        XCTAssertEqual(retainedAudio, Data([0x01]))
    }

    func testChildServiceCannotRebindAnAlreadyScopedClientToNewAccount() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话客户端派生出的子服务不能重新绑定新账号")
            return MockHTTPResponse(statusCode: 500)
        }
        let client = APIClient(
            tokenStore: InMemoryTokenStore(token: "old-token"), session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(), sessionContext: context
        ).scopedToCurrentSession()
        context.advance()
        // 模拟旧 LessonsService 在切换登录之后才派生 speakingService 的边界情况。
        let service = LessonSpeakingService(client: client)
        do {
            _ = try await service.capabilities()
            XCTFail("重复绑定必须保留原会话代次")
        } catch is CancellationError { }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testSessionSwitchWhileReadingTokenAlsoPreventsNetworkRequest() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("读取 token 期间换账号，也必须在发送请求之前取消")
            return MockHTTPResponse(statusCode: 500)
        }
        // 让 TokenStore 在返回 token 前切换代次，可确定性覆盖第二次会话检查，无需 sleep。
        let service = speakingTestService(harness, context: context,
                                          tokenStore: SpeakingSwitchingTokenStore(context: context))
        do {
            _ = try await service.transcribe(recordingId: "99")
            XCTFail("不能把读取 token 期间发生的会话切换漏掉")
        } catch is CancellationError { }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

/// 回调运行于 URLProtocol 的执行线程，所以这些纯同步断言放在非 MainActor 的文件级函数中。
/// Bearer 只允许进入请求头；查询串、用户信息、片段和 URL 字符串均不应包含访问凭据。
private func assertSpeakingRequest(_ request: URLRequest, method: String, path: String,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
    XCTAssertEqual(request.httpMethod, method, file: file, line: line)
    let url = try XCTUnwrap(request.url, file: file, line: line)
    XCTAssertEqual(url.path, path, file: file, line: line)
    XCTAssertNil(url.query, file: file, line: line)
    XCTAssertNil(url.user, file: file, line: line)
    XCTAssertNil(url.password, file: file, line: line)
    XCTAssertNil(url.fragment, file: file, line: line)
    XCTAssertFalse(url.absoluteString.contains("speaking-test-token"), file: file, line: line)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer speaking-test-token", file: file, line: line)
    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json", file: file, line: line)
    XCTAssertFalse(request.httpShouldHandleCookies, file: file, line: line)
    XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"), file: file, line: line)
}

/// 不调用 RecordingMultipart 来生成预期值，否则实现和测试可能共享同一个错误。
/// 从实际 Content-Type 取随机 boundary，其他协议字节由测试独立规定；音频始终以 Data 拼接。
private func assertSpeakingMultipart(_ request: URLRequest, audio: Data, version: Int, index: Int, duration: Int,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
    let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"), file: file, line: line)
    let prefix = "multipart/form-data; boundary="
    XCTAssertTrue(contentType.hasPrefix(prefix), file: file, line: line)
    let boundary = String(contentType.dropFirst(prefix.count))
    XCTAssertFalse(boundary.isEmpty, file: file, line: line)
    XCTAssertLessThanOrEqual(boundary.utf8.count, 70, file: file, line: line)
    XCTAssertTrue(boundary.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
    }, "不加引号的 boundary 只应使用安全的 ASCII 字符", file: file, line: line)
    var expected = Data((
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"contentVersion\"\r\n\r\n\(version)\r\n" +
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"sentenceIndex\"\r\n\r\n\(index)\r\n" +
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"durationMs\"\r\n\r\n\(duration)\r\n" +
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.m4a\"\r\n" +
        "Content-Type: audio/mp4\r\n\r\n"
    ).utf8)
    expected.append(audio)
    expected.append(Data("\r\n--\(boundary)--\r\n".utf8))
    // 正文流只能可靠地消费一次，因此在 URLProtocol 回调内读取，不事后再次读取请求流。
    let actual = try requestBodyData(request)
    XCTAssertEqual(actual, expected, "只允许 file/contentVersion/sentenceIndex/durationMs 四个字段，且二进制必须原样保留",
                   file: file, line: line)
}

/// async 错误用 do/catch 检查，不能传入 XCTAssertThrowsError 的同步 autoclosure。
@MainActor
private func assertSpeakingInvalidRequest(_ description: String, operation: () async throws -> Void,
                                          file: StaticString = #filePath, line: UInt = #line) async {
    do {
        try await operation()
        XCTFail("应拒绝非法参数：\(description)", file: file, line: line)
    } catch APIError.invalidRequest { }
    catch {
        XCTFail("\(description) 应返回 invalidRequest，实际为 \(error)", file: file, line: line)
    }
}

/// 每次生成唯一的真实文件；各测试立即注册 defer，即使断言或请求抛错也会清理。
/// 如果写入本身失败，辅助函数负责删除可能留下的半成品，因为调用方还没拿到 URL。
private func speakingTemporaryFile(_ data: Data, name: String = "recording.m4a") throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)-\(name)")
    do {
        try data.write(to: url)
        return url
    } catch {
        try? FileManager.default.removeItem(at: url)
        throw error
    }
}

/// JSONSerialization 生成真正的 JSON null，并保持 ID 为字符串；不会经由浮点数丢失大整数精度。
private func speakingRecordingData(id: String = "99", lessonID: String = "10", version: Int = 3, index: Int = 1,
                                   sizeBytes: Int = 4, duration: Int = 1_500, status: String = "UPLOADED",
                                   transcript: String? = nil, score: Double? = nil, selfRating: Int? = 4) throws -> Data {
    let object: [String: Any] = [
        "id": id, "lessonId": lessonID, "contentVersion": version, "sentenceIndex": index,
        "expectedText": "Hello, world.", "mediaUrl": "/api/v1/media/\(id)/content",
        "contentType": "audio/mp4", "sizeBytes": sizeBytes, "durationMs": duration,
        "selfRating": selfRating.map { $0 as Any } ?? NSNull(),
        "transcript": transcript.map { $0 as Any } ?? NSNull(),
        "score": score.map { $0 as Any } ?? NSNull(), "status": status,
        "scoringMethod": "WORD_EDIT_DISTANCE_V1", "scoreNotice": "仅比较转写文本与参考句的词序，不是发音评分",
        "createdAt": "2026-12-06T12:00:00.123Z"
    ]
    return try JSONSerialization.data(withJSONObject: object)
}

/// 服务路径已经包含 /api/v1，因此只传域名根地址，重复拼接 API 前缀会被路径断言发现。
/// 每个服务使用独立通知中心和会话代次，401 或会话切换不会影响其他测试。
@MainActor
private func speakingTestService(_ harness: NetworkTestHarness, context: SessionContext = SessionContext(),
                                 tokenStore: (any TokenStore)? = nil) -> LessonSpeakingService {
    LessonSpeakingService(client: APIClient(
        tokenStore: tokenStore ?? InMemoryTokenStore(token: "speaking-test-token"), session: harness.session,
        baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
        notificationCenter: NotificationCenter(), sessionContext: context
    ))
}

/// 只模拟凭据读取时的会话竞态，HTTP 请求仍由真实 APIClient 处理。
private struct SpeakingSwitchingTokenStore: TokenStore {
    let context: SessionContext

    func accessToken() async -> String? {
        context.advance()
        return "new-account-token"
    }
}

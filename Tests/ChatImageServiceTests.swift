import Foundation
import XCTest
@testable import EnglishLearning

// 固定且有意不排序的服务端 ID，便于发现请求编码偷偷排序或改写引用的问题。
let chatImageTestIDs = [
    "cccccccc-1111-4111-8111-111111111111",
    "aaaaaaaa-2222-4222-8222-222222222222",
    "bbbbbbbb-3333-4333-8333-333333333333",
    "dddddddd-4444-4444-8444-444444444444",
    "eeeeeeee-5555-4555-8555-555555555555",
    "ffffffff-6666-4666-8666-666666666666"
]

/// 此处只测试传输层，因此字节用于检验二进制原样传输，不要求它能被图片解码器打开。
func chatImageTestData(_ marker: UInt8 = 1) -> Data {
    Data([0xff, 0xd8, 0x00, marker, 0x0d, 0x0a, 0xff, 0xd9])
}

func chatImageTestFixture(id: String = chatImageTestIDs[0], contentType: String = "image/jpeg") -> [String: Any] {
    ["id": id, "url": "/api/v1/ai/conversations/media/\(id)/content", "contentType": contentType]
}

/// URLProtocol 和进度 delegate 可能在后台线程回调；锁让测试记录也遵守线程安全要求。
/// append 返回本次记录的序号，重试测试据此分配响应，不依赖线程调度或延时猜测。
final class ChatImageTestLog<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []

    @discardableResult
    func append(_ value: Value) -> Int {
        lock.lock()
        defer { lock.unlock() }
        values.append(value)
        return values.count
    }

    var snapshot: [Value] {
        lock.lock()
        defer { lock.unlock() }
        return values
    }
}

/// 复用既有 body 读取工具，只剥离 multipart 外壳，方便比较不同随机 boundary 下的原始图片。
func chatImageTestUploadedData(_ request: URLRequest) throws -> Data {
    let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
    let boundary = try XCTUnwrap(contentType.components(separatedBy: "boundary=").last)
    let body = try requestBodyData(request)
    let header = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"image.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
    let footer = Data("\r\n--\(boundary)--\r\n".utf8)
    XCTAssertTrue(body.starts(with: header))
    XCTAssertTrue(body.suffix(footer.count).elementsEqual(footer))
    guard body.count >= header.count + footer.count else {
        throw APIError.invalidResponse
    }
    return Data(body.dropFirst(header.count).dropLast(footer.count))
}

final class ChatImageServiceTests: XCTestCase {
    func testMultipartUsesFileJPEGCRLFBearerAndNoIdempotency() async throws {
        // 逐字节比较整个请求体，同时保护字段名、JPEG 声明、CRLF 和结束边界。
        let bytes = chatImageTestData()
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/images")
            XCTAssertNil(request.url?.query)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertEqual(request.timeoutInterval, 90)
            let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
            XCTAssertTrue(type.hasPrefix("multipart/form-data; boundary=ChatImage-"))
            let boundary = try XCTUnwrap(type.components(separatedBy: "boundary=").last)
            var expected = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"image.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8)
            expected.append(bytes)
            expected.append(Data("\r\n--\(boundary)--\r\n".utf8))
            XCTAssertEqual(try requestBodyData(request), expected)
            return try chatJSON(chatImageTestFixture())
        }
        let image = try await chatTestService(harness).uploadImage(data: bytes, progress: { _ in })
        XCTAssertEqual(image.id, chatImageTestIDs[0])
        XCTAssertEqual(image.contentType, "image/jpeg")
        XCTAssertEqual(image.url, "/api/v1/ai/conversations/media/\(image.id)/content")
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testEmptyAndOversizedDataAreRejectedBeforeNetwork() async throws {
        // 多一字节就超限；通过真实 service 验证拒绝发生在创建网络请求之前。
        let harness = try NetworkTestHarness { _ in
            XCTFail("无效图片不应访问网络")
            return MockHTTPResponse(statusCode: 500)
        }
        for bytes in [Data(), Data(repeating: 0, count: ChatImageMultipart.maximumBytes + 1)] {
            do {
                _ = try await chatTestService(harness).uploadImage(data: bytes, progress: { _ in })
                XCTFail("空数据或超限数据必须被拒绝")
            } catch APIError.invalidRequest { }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testExactlyFiveMiBIsAcceptedByMultipart() throws {
        // 上限比较针对图片字节，不把 multipart 的头尾开销算入 5 MiB。
        let bytes = Data(repeating: 0x5a, count: 5 * 1_024 * 1_024)
        let multipart = try ChatImageMultipart.make(data: bytes)
        XCTAssertGreaterThan(multipart.body.count, bytes.count)
        XCTAssertNotNil(multipart.body.range(of: bytes))
    }

    func testHTTP401413And503NeverAutomaticallyRetransmit() async throws {
        // 三种可见错误都只能发出一次 POST，重传必须由用户显式触发。
        for status in [401, 413, 503] {
            let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: status) }
            do {
                _ = try await chatTestService(harness).uploadImage(data: chatImageTestData(), progress: { _ in })
                XCTFail("HTTP \(status) 必须抛出")
            } catch APIError.http(let actual, _, _) {
                XCTAssertEqual(actual, status)
            }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testInvalidUploadIdentityAndContentTypeAreRejected() async throws {
        // 可解码的 DTO 仍可能不满足业务约束：图片引用必须是规范小写 UUID，类型必须是图片。
        let fixtures = [
            chatImageTestFixture(id: ""),
            chatImageTestFixture(id: "not-a-uuid"),
            chatImageTestFixture(id: chatImageTestIDs[0].uppercased()),
            chatImageTestFixture(id: chatImageTestIDs[0].replacingOccurrences(of: "-", with: "")),
            chatImageTestFixture(contentType: "application/json"),
            chatImageTestFixture(contentType: "")
        ]
        for fixture in fixtures {
            let harness = try NetworkTestHarness { _ in try chatJSON(fixture) }
            do {
                _ = try await chatTestService(harness).uploadImage(data: chatImageTestData(), progress: { _ in })
                XCTFail("无效 DTO 不能成为可发送的图片引用")
            } catch APIError.invalidResponse { }
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testMissingNullAndWrongTypedUploadFieldsFailDecoding() async throws {
        // 所有三个 DTO 字段均为必填 String，缺失、null 或错误类型均不能默认为上传成功。
        for field in ["id", "url", "contentType"] {
            for replacement in [nil, NSNull(), 42] as [Any?] {
                var fixture = chatImageTestFixture()
                if let replacement = replacement { fixture[field] = replacement }
                else { fixture.removeValue(forKey: field) }
                let response = try chatJSON(fixture)
                let harness = try NetworkTestHarness { _ in response }
                do {
                    _ = try await chatTestService(harness).uploadImage(data: chatImageTestData(), progress: { _ in })
                    XCTFail("字段 \(field) 无效时必须解码失败")
                } catch APIError.decoding { }
                XCTAssertEqual(harness.requests.count, 1)
            }
        }
    }

    func testOldSessionCannotStartImageUpload() async throws {
        // 服务在初始化时绑定登录代次；换号后旧服务不能借用新会话发请求。
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("旧会话不得上传")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = chatTestService(harness, context: context)
        context.advance()
        do {
            _ = try await service.uploadImage(data: chatImageTestData(), progress: { _ in })
            XCTFail("旧登录应取消")
        } catch is CancellationError { }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testSessionChangeDiscardsInFlightSuccessfulUpload() async throws {
        // 请求已发出后切换会话，即使旧请求收到合法 DTO，也不能把引用交给新账号。
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            context.advance()
            return try chatJSON(chatImageTestFixture())
        }
        let service = chatTestService(harness, context: context)
        do {
            _ = try await service.uploadImage(data: chatImageTestData(), progress: { _ in })
            XCTFail("旧会话迟到的成功响应也必须丢弃")
        } catch is CancellationError { }
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testImageOnlyTurnSendsEmptyTextOrderedIDsAndCamelCase() async throws {
        // 五张图片位于合法上限；空字符串必须实际出现在 JSON，不能省略或替换成占位文字。
        let ids = Array(chatImageTestIDs.prefix(5))
        let key = UUID()
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/\(chatTestConversationId)/turns/stream")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), key.uuidString)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["text", "imageIds", "replyLanguage"])
            XCTAssertEqual(body["text"] as? String, "")
            XCTAssertEqual(body["imageIds"] as? [String], ids)
            XCTAssertEqual(body["replyLanguage"] as? String, "english")
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                    chunks: [Data("event: done\ndata: {}\n\n".utf8)])
        }
        let stream = try chatTestService(harness).sendTurn(conversationID: chatTestConversationId,
                                                         text: "", key: key, imageIDs: ids)
        var eventCount = 0
        for await result in stream {
            _ = try result.get()
            eventCount += 1
        }
        XCTAssertEqual(eventCount, 1)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testTooManyDuplicateAndNoncanonicalImageIDsFailBeforeNetwork() throws {
        // 拒绝而不是自动截断、去重或改成小写，才能保证幂等比较所用的原始顺序不变。
        let harness = try NetworkTestHarness { _ in
            XCTFail("无效图片引用不得请求网络")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = chatTestService(harness)
        let invalidLists = [chatImageTestIDs, [chatImageTestIDs[0], chatImageTestIDs[0]],
                            [chatImageTestIDs[0].uppercased()], ["not-a-uuid"], [""],
                            [" \(chatImageTestIDs[0])"],
                            [chatImageTestIDs[0].replacingOccurrences(of: "-", with: "")]]
        for ids in invalidLists {
            XCTAssertThrowsError(try service.sendTurn(conversationID: chatTestConversationId,
                                                       text: "Describe these.", key: UUID(), imageIDs: ids)) { error in
                guard case APIError.invalidRequest = error else { return XCTFail("错误分类不符：\(error)") }
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testPureEmptyOrWhitespaceTextWithoutImagesIsRejected() throws {
        // 纯空白不能创建回合；图片为空时，换行和制表符也不算正文。
        let harness = try NetworkTestHarness { _ in
            XCTFail("空回合不得请求网络")
            return MockHTTPResponse(statusCode: 500)
        }
        for text in ["", " \n\t ", "\u{3000}"] {
            XCTAssertThrowsError(try chatTestService(harness).sendTurn(
                conversationID: chatTestConversationId, text: text, key: UUID()
            )) { error in
                guard case APIError.invalidRequest = error else { return XCTFail("错误分类不符：\(error)") }
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testUTF16LimitRejectsLongTextEvenWithImages() throws {
        // 一个表情占两个 UTF-16 单位；不能误用 Swift 的字符数，也不能因附带图片而跳过上限。
        let harness = try NetworkTestHarness { _ in
            XCTFail("超长正文不得请求网络")
            return MockHTTPResponse(statusCode: 500)
        }
        for text in [String(repeating: "a", count: 2_001), String(repeating: "😀", count: 1_001)] {
            for ids in [[], [chatImageTestIDs[0]]] {
                XCTAssertThrowsError(try chatTestService(harness).sendTurn(
                    conversationID: chatTestConversationId, text: text, key: UUID(), imageIDs: ids
                )) { error in
                    guard case APIError.invalidRequest = error else { return XCTFail("错误分类不符：\(error)") }
                }
            }
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testExactlyTwoThousandUTF16UnitsAreSentUnchanged() async throws {
        // 保留首尾空格；它们也计入上限，发送前不能 trim 破坏重试正文。
        let text = " " + String(repeating: "😀", count: 999) + " "
        XCTAssertEqual(text.utf16.count, 2_000)
        let harness = try NetworkTestHarness { request in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
            XCTAssertEqual(body["text"] as? String, text)
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                    chunks: [Data("event: done\ndata: {}\n\n".utf8)])
        }
        let stream = try chatTestService(harness).sendTurn(conversationID: chatTestConversationId,
                                                         text: text, key: UUID(), imageIDs: [chatImageTestIDs[0]])
        for await result in stream { _ = try result.get() }
        XCTAssertEqual(harness.requests.count, 1)
    }
}

final class ChatImageUploadProgressTests: XCTestCase {
    func testProgressUsesTotalBytesAndClampsToZeroThroughOne() throws {
        // URLProtocol 不会模拟真实上传进度，因此直接调用系统 delegate 入口验证计算。
        let log = ChatImageTestLog<Double>()
        let delegate = APIUploadProgressDelegate { _ = log.append($0) }
        let harness = try NetworkTestHarness { _ in
            XCTFail("手动 delegate 测试不应启动网络任务")
            return MockHTTPResponse()
        }
        let task = harness.session.dataTask(with: harness.baseURL)
        defer { task.cancel() }
        for sent in [Int64(-10), 0, 25, 100, 150] {
            delegate.urlSession(harness.session, task: task, didSendBodyData: 7,
                                totalBytesSent: sent, totalBytesExpectedToSend: 100)
        }
        XCTAssertEqual(log.snapshot, [0, 0, 0.25, 1, 1])
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testUnknownZeroAndNegativeExpectedLengthsDoNotReportProgress() throws {
        // 无总长度时不能伪造百分比，也不能做除零运算。
        let log = ChatImageTestLog<Double>()
        let delegate = APIUploadProgressDelegate { _ = log.append($0) }
        let harness = try NetworkTestHarness { _ in MockHTTPResponse() }
        let task = harness.session.dataTask(with: harness.baseURL)
        defer { task.cancel() }
        for expected in [NSURLSessionTransferSizeUnknown, Int64(0), Int64(-10)] {
            delegate.urlSession(harness.session, task: task, didSendBodyData: 20,
                                totalBytesSent: 20, totalBytesExpectedToSend: expected)
        }
        XCTAssertTrue(log.snapshot.isEmpty)
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

final class SSEClientTests: XCTestCase {
    func testMultipleEventsAndRequestResumeParameters() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream; charset=utf-8"], chunks: [Data(
                ": heartbeat\nevent: delta\ndata: first\ndata: second\n\nid: 8\nretry: 10\ndata: done\n\n".utf8
            )])
        }
        let token = UUID().uuidString
        let client = SSEClient(
            tokenStore: InMemoryTokenStore(token: token), session: harness.session, baseURL: harness.baseURL
        )
        let cursor = "8+next&中文"
        let events = try await collect(client.stream(
            path: "events",
            queryItems: [URLQueryItem(name: "room", value: "study"), URLQueryItem(name: "lastSeq", value: "old")],
            lastSeq: cursor
        ))

        XCTAssertEqual(events, [SSEEvent(event: "delta", data: "first\nsecond"), SSEEvent(event: "message", data: "done")])
        XCTAssertEqual(harness.requests.count, 1)
        let request = try XCTUnwrap(harness.requests.first)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.timeoutInterval, 30)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.path, "/api/v1/events")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, [
            URLQueryItem(name: "room", value: "study"), URLQueryItem(name: "lastSeq", value: cursor)
        ])
    }

    func testSplitLinesAndUTF8CharactersAcrossNetworkChunks() async throws {
        // 每个字节单独 didLoad：覆盖字段名、半行、三字节中文字符和 CRLF 都被拆开的情况。
        let source = "\u{FEFF}event: delta\r\ndata: 你好\r\ndata: world\r\n\r\ndata: next\r\n\r\n"
        let chunks = source.utf8.map { Data([$0]) }
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: chunks)
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let events = try await collect(client.stream(path: "events"))
        XCTAssertEqual(events, [SSEEvent(event: "delta", data: "你好\nworld"), SSEEvent(event: "message", data: "next")])
        let request = try XCTUnwrap(harness.requests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let url = try XCTUnwrap(request.url)
        XCTAssertNil(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    }

    func testCRSeparatorsEmptyDataAndSpaces() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(
                "event: ignored\r\rdata:\r\revent:\rdata:  keep: spaces \r\rdata\r\r".utf8
            )])
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let events = try await collect(client.stream(path: "events"))
        XCTAssertEqual(events, [
            SSEEvent(event: "message", data: ""),
            SSEEvent(event: "message", data: " keep: spaces "),
            SSEEvent(event: "message", data: "")
        ])
    }

    func testEOFDiscardsUnterminatedEventWithoutReconnect() async throws {
        // 第二条消息虽然有完整 data 行，但缺少事件结束空行；第三段则连一行都未收全。
        for suffix in ["data: unfinished\n", "data: half"] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(
                    ("data: complete\n\n" + suffix).utf8
                )])
            }
            let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
            let events = try await collect(client.stream(path: "events"))
            XCTAssertEqual(events, [SSEEvent(event: "message", data: "complete")])
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testHTTPFailuresAreStreamFailuresWithoutReconnect() async throws {
        for status in [401, 500] {
            let harness = try NetworkTestHarness { _ in
                MockHTTPResponse(statusCode: status, chunks: [Data(#"{"code":"DENIED","message":"请求失败"}"#.utf8)])
            }
            let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
            var failures = 0
            for await result in client.stream(path: "events") {
                switch result {
                case .success:
                    XCTFail("HTTP 错误不应输出 SSE 事件")
                case .failure(.http(let statusCode, let code, let message)):
                    failures += 1
                    XCTAssertEqual(statusCode, status)
                    XCTAssertEqual(code, "DENIED")
                    XCTAssertEqual(message, "请求失败")
                case .failure(let error):
                    XCTFail("错误分类不正确：\(error)")
                }
            }
            XCTAssertEqual(failures, 1)
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testConnectionFailureEndsStreamWithoutReconnect() async throws {
        let harness = try NetworkTestHarness { _ in
            // 握手后立即断线；可以与握手前失败复用同一套 APIError.network 分类。
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], error: URLError(.networkConnectionLost))
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        var failures = 0
        for await result in client.stream(path: "events") {
            switch result {
            case .failure(.network(let underlying)):
                failures += 1
                XCTAssertEqual((underlying as? URLError)?.code, .networkConnectionLost)
            default:
                XCTFail("断线应输出网络错误")
            }
        }
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testUnexpectedContentTypeIsRejected() async throws {
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(chunks: [Data(#"{"ok":true}"#.utf8)])
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        var failures = 0
        for await result in client.stream(path: "events") {
            if case .failure(.invalidResponse) = result {
                failures += 1
            } else {
                XCTFail("非 SSE 响应不应被当作事件流")
            }
        }
        XCTAssertEqual(failures, 1)
    }

    func testCancellingConsumerStopsUnderlyingConnection() async throws {
        let received = expectation(description: "已收到首条事件")
        let stopped = expectation(description: "URLProtocol 收到取消")
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(
                headers: ["Content-Type": "text/event-stream"],
                chunks: [Data("data: ready\n\n".utf8)],
                keepsConnectionOpen: true,
                onStop: { stopped.fulfill() }
            )
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let consumer = Task {
            for await result in client.stream(path: "events") {
                switch result {
                case .success(let event):
                    XCTAssertEqual(event.data, "ready")
                    received.fulfill()
                case .failure(let error):
                    XCTFail("主动取消不应输出业务失败：\(error)")
                }
            }
        }
        defer { consumer.cancel() }
        // 用 XCTest 的异步等待释放执行线程，不通过 sleep 猜测 URLSession 的处理时序。
        await fulfillment(of: [received], timeout: 3)
        consumer.cancel()
        await fulfillment(of: [stopped], timeout: 3)
        await consumer.value
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testParserDoesNotEmitBeforeEventDelimiter() {
        // 单独断言状态机时序，防止 URLSession 合并相邻数据块后掩盖“提前派发”的缺陷。
        var parser = SSEParser()
        for byte in "event: delta\ndata: half".utf8 {
            XCTAssertNil(parser.consume(byte))
        }
        for byte in " line\n".utf8 {
            XCTAssertNil(parser.consume(byte))
        }
        XCTAssertEqual(parser.consume(0x0A), SSEEvent(event: "delta", data: "half line"))
    }

    func testCombiningMarksAfterProtocolSeparatorsArePreserved() async throws {
        // 组合重音符会与前面的冒号或空格形成 Swift 字形簇，协议解析仍应按 ASCII 字节分隔。
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(
                "data:\u{0301}\n\ndata: \u{0301}\n\n".utf8
            )])
        }
        let client = SSEClient(tokenStore: InMemoryTokenStore(), session: harness.session, baseURL: harness.baseURL)
        let events = try await collect(client.stream(path: "events"))
        XCTAssertEqual(events, [SSEEvent(event: "message", data: "\u{0301}"), SSEEvent(event: "message", data: "\u{0301}")])
    }

    private func collect(_ stream: AsyncStream<Result<SSEEvent, APIError>>) async throws -> [SSEEvent] {
        var events: [SSEEvent] = []
        for await result in stream {
            events.append(try result.get())
        }
        return events
    }
}

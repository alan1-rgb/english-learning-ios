import Foundation
import XCTest
@testable import EnglishLearning

final class ChatSyncServiceTests: XCTestCase {
    func testEventsUsesNonAIPathBearerClientIDAndOptionalResumeCursor() async throws {
        let clientID = UUID()
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/conversations/\(chatTestConversationId)/events")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
            XCTAssertNil(request.httpBody)
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [
                Data("event: ready\ndata: {\"seq\":9007199254740990,\"reset\":true}\n\n".utf8)
            ])
        }
        let service = chatTestService(harness)
        let cursors: [Int64?] = [nil, 0, 9_007_199_254_740_990]
        for seq in cursors {
            var count = 0
            for await result in try service.events(conversationID: chatTestConversationId, lastSeq: seq, clientID: clientID).events {
                _ = try ChatConversationEvent.parse(result.get())
                count += 1
            }
            XCTAssertEqual(count, 1)
        }
        XCTAssertEqual(harness.requests.count, 3)
        let queries = harness.requests.map { request in
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        }
        for query in queries {
            XCTAssertEqual(query.filter { $0.name == "clientId" }.map(\.value), [clientID.uuidString])
        }
        XCTAssertFalse(queries[0].contains { $0.name == "lastSeq" })
        XCTAssertEqual(queries[1].filter { $0.name == "lastSeq" }.map(\.value), ["0"])
        XCTAssertEqual(queries[2].filter { $0.name == "lastSeq" }.map(\.value), ["9007199254740990"])
    }

    func testSendAndRetryCarrySameClientHeaderAsSubscriptionWithoutChangingJSON() async throws {
        let clientID = UUID()
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Conversation-Client-Id"), clientID.uuidString)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            if request.url?.path.hasSuffix("/retry/stream") == true {
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                XCTAssertNil(request.httpBody)
                XCTAssertNil(request.httpBodyStream)
            } else {
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
                XCTAssertEqual(json["text"] as? String, "Hello")
                XCTAssertNil(json["clientId"], "页面标识是请求头，不增加后端 Send DTO 字段")
            }
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"])
        }
        let service = chatTestService(harness)
        let streams = try [
            service.sendTurn(conversationID: chatTestConversationId, text: "Hello", key: UUID(), clientID: clientID),
            service.retryTurn(conversationID: chatTestConversationId, turnID: "1", clientID: clientID)
        ]
        for stream in streams { for await result in stream { _ = try result.get() } }
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testInvalidCursorOrIDNeverStartsNetworkAndOldAccountCannotSubscribe() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in
            XCTFail("非法参数或旧账号不应访问网络")
            return MockHTTPResponse(statusCode: 500)
        }
        let service = chatTestService(harness, context: context)
        for seq in [Int64(-1), 9_007_199_254_740_992] {
            XCTAssertThrowsError(try service.events(conversationID: chatTestConversationId, lastSeq: seq, clientID: UUID()))
        }
        XCTAssertThrowsError(try service.events(conversationID: "../other", lastSeq: nil, clientID: UUID()))
        context.advance()
        for await _ in try service.events(conversationID: chatTestConversationId, lastSeq: 100, clientID: UUID()).events {
            XCTFail("旧账号订阅应静默结束")
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

@MainActor
final class ChatSyncLifecycleTests: XCTestCase {
    func testStoppingWhileSnapshotIsSuspendedCancelsRealSSEProducer() async throws {
        let fetching = expectation(description: "同步器已离开事件等待并进入 GET")
        let stopped = expectation(description: "GET 仍挂起时 SSE 已关闭")
        let harness = try NetworkTestHarness { _ in
            MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                             chunks: [Data("event: ready\ndata: {\"seq\":100,\"reset\":true}\n\n".utf8)],
                             keepsConnectionOpen: true, onStop: { stopped.fulfill() })
        }
        let service = chatTestService(harness)
        var pending: CheckedContinuation<ChatConversationDetail, Error>?
        let sync = ChatConversationSync(conversationID: chatTestConversationId, fetch: {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                fetching.fulfill()
            }
        }, subscribe: { try service.events(conversationID: chatTestConversationId, lastSeq: $0, clientID: UUID()) })
        sync.onSnapshot = { _ in XCTFail("离页后返回的 GET 不能再更新页面") }
        sync.start()
        await fulfillment(of: [fetching], timeout: 3)
        let stoppedTask = sync.stop()
        await fulfillment(of: [stopped], timeout: 3)
        try XCTUnwrap(pending).resume(returning: chatSyncDetail())
        await stoppedTask?.value
        XCTAssertNil(sync.lastSeq, "被取消的首次对齐不能确认 ready 水位")
    }

    func testMalformedEventClosesOldNetworkConnectionBeforeReconnect() async throws {
        let oldStopped = expectation(description: "损坏事件导致旧连接释放")
        let aligned = expectation(description: "新连接已完成全量对齐")
        let harness = try NetworkTestHarness { request in
            guard request.url?.path.hasSuffix("/events") == true else { return try chatJSON(chatDetailFixture()) }
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let resume = items.contains { $0.name == "lastSeq" }
            var wire = "event: ready\ndata: {\"seq\":100,\"reset\":\(resume ? "false" : "true")}\n\n"
            if !resume { wire += "event: turn-delta\ndata: {\n\n" }
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [Data(wire.utf8)],
                                    keepsConnectionOpen: true, onStop: resume ? nil : { oldStopped.fulfill() })
        }
        let service = chatTestService(harness)
        let clientID = UUID()
        var snapshots = 0
        let sync = ChatConversationSync(conversationID: chatTestConversationId,
                                        fetch: { try await service.conversation(id: chatTestConversationId) },
                                        subscribe: { try service.events(conversationID: chatTestConversationId,
                                                                        lastSeq: $0, clientID: clientID) }, sleep: { _ in })
        defer { sync.stop() }
        sync.onSnapshot = { _ in snapshots += 1; if snapshots == 2 { aligned.fulfill() } }
        sync.start()
        await fulfillment(of: [oldStopped, aligned], timeout: 3)
        XCTAssertEqual(harness.requests.filter { $0.url?.path.hasSuffix("/events") == true }.count, 2)
        XCTAssertEqual(sync.lastSeq, 100)
    }

    func testRealSSEClientReconnectRequestUsesLastAppliedSequence() async throws {
        let resumed = expectation(description: "第二条真实 mock 连接完成补发")
        let stopped = expectation(description: "重连后的网络连接已取消")
        let first = try [chatSyncReady(100), chatSyncTurn(101, status: "pending")]
        let second = try [chatSyncReady(102, reset: false), chatSyncTurn(102)]
        let clientID = UUID()
        let harness = try NetworkTestHarness { request in
            guard request.url?.path.hasSuffix("/events") == true else {
                return try chatJSON(chatDetailFixture())
            }
            let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let cursor = items.first { $0.name == "lastSeq" }?.value
            let isResume = cursor != nil
            if isResume { XCTAssertEqual(cursor, "101") }
            XCTAssertEqual(items.first { $0.name == "clientId" }?.value, clientID.uuidString)
            let wire = (isResume ? second : first).map { "event: \($0.event)\ndata: \($0.data)\n\n" }.joined()
            // 每个字节单独交付，验证实际解析器与同步器串联，而不是只记录注入闭包参数。
            return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                    chunks: wire.utf8.map { Data([$0]) }, keepsConnectionOpen: isResume,
                                    onStop: isResume ? { stopped.fulfill() } : nil)
        }
        let service = chatTestService(harness)
        var delays: [UInt64] = []
        let sync = ChatConversationSync(conversationID: chatTestConversationId,
                                        fetch: { try await service.conversation(id: chatTestConversationId) },
                                        subscribe: { try service.events(conversationID: chatTestConversationId,
                                                                        lastSeq: $0, clientID: clientID) },
                                        sleep: { delays.append($0) })
        defer { sync.stop() }
        sync.onEvent = { if $0.sequence == 102 { resumed.fulfill() } }
        sync.start()
        await fulfillment(of: [resumed], timeout: 3)
        sync.stop()
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertEqual(sync.lastSeq, 102)
        XCTAssertEqual(delays, [1_000_000_000])
        XCTAssertEqual(harness.requests.filter { $0.url?.path.hasSuffix("/events") == true }.count, 2)
    }

    func testActivationUsesSameClientIDForEventsAndSendingAndDeactivationStopsConnection() async throws {
        let subscribed = expectation(description: "真实 SSEClient 已订阅 events")
        let stopped = expectation(description: "离页已关闭 events 网络连接")
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/events") == true {
                subscribed.fulfill()
                return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                        chunks: [Data("event: ready\ndata: {\"seq\":100,\"reset\":true}\n\n".utf8)],
                                        keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            }
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            if request.url?.path.hasSuffix("/tts/status") == true { return try chatJSON(["configured": false]) }
            if request.httpMethod == "POST" {
                let event = try chatSyncEvent("result", chatDetailFixture(turns: [chatTurnFixture(id: "1")]))
                return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"],
                                        chunks: [Data("event: result\ndata: \(event.data)\n\n".utf8)])
            }
            return try chatJSON(chatDetailFixture())
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        defer { model.deactivate() }
        await model.activate()
        await fulfillment(of: [subscribed], timeout: 3)
        model.draft = "I like coffee."
        await model.send()
        XCTAssertEqual(model.turns.first?.status, .done)
        let eventRequest = try XCTUnwrap(harness.requests.first { $0.url?.path.hasSuffix("/events") == true })
        let url = try XCTUnwrap(eventRequest.url)
        let clientID = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "clientId" }?.value)
        let post = try XCTUnwrap(harness.requests.first { $0.httpMethod == "POST" })
        XCTAssertEqual(post.value(forHTTPHeaderField: "X-Conversation-Client-Id"), clientID)
        XCTAssertNotNil(UUID(uuidString: clientID))
        model.deactivate()
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertEqual(harness.requests.filter { $0.url?.path.hasSuffix("/events") == true }.count, 1)
    }
}

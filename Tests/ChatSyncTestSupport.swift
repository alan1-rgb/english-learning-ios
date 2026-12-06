import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 所有 seq、事件名和 JSON 字段均来自后端 events 协议，不复用 POST 的 delta 夹具。
func chatSyncEvent(_ name: String, _ payload: [String: Any]) throws -> SSEEvent {
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    return SSEEvent(event: name, data: String(decoding: data, as: UTF8.self))
}

func chatSyncReady(_ seq: Int64, reset: Bool = true) throws -> SSEEvent {
    try chatSyncEvent("ready", ["seq": seq, "reset": reset])
}

func chatSyncTurn(_ seq: Int64, id: String = "1", status: String = "completed") throws -> SSEEvent {
    let name = status == "pending" ? "turn-created" : status == "failed" ? "turn-failed" : "turn-completed"
    return try chatSyncEvent(name, ["seq": seq, "turn": chatTurnFixture(id: id, status: status)])
}

func chatSyncDelta(_ seq: Int64, id: String = "1", text: String) throws -> SSEEvent {
    try chatSyncEvent("turn-delta", ["seq": seq, "turnId": id, "text": text])
}

func chatSyncDetail(_ turns: [[String: Any]] = [], id: String = chatTestConversationId) throws -> ChatConversationDetail {
    try JSONDecoder().decode(ChatConversationDetail.self, from: JSONSerialization.data(
        withJSONObject: chatDetailFixture(id: id, turns: turns)
    ))
}

/// 测试手动推进每条连接，不依赖 sleep 猜网络时序；生产实现仍通过真实 SSEClient 发出请求。
@MainActor
final class ChatSyncDriver {
    private(set) var cursors: [Int64?] = []
    private(set) var connections: [ChatConversationSync.Stream.Continuation] = []
    private(set) var fetchCount = 0
    var onConnect: ((Int) -> Void)?
    var onFetch: ((Int) async throws -> ChatConversationDetail)?
    var onStop: (() -> Void)?
    let initial: ChatConversationDetail

    init(_ turns: [[String: Any]] = []) throws { initial = try chatSyncDetail(turns) }

    func makeSync(sleep: @escaping ChatConversationSync.Sleep = { try await Task.sleep(nanoseconds: $0) }) -> ChatConversationSync {
        ChatConversationSync(conversationID: chatTestConversationId, fetch: { [self] in
            fetchCount += 1
            if let onFetch = onFetch { return try await onFetch(fetchCount) }
            return initial
        }, subscribe: { [self] cursor in
            cursors.append(cursor)
            let stream = ChatConversationSync.Stream { continuation in
                connections.append(continuation)
                let onStop = self.onStop
                continuation.onTermination = { _ in onStop?() }
            }
            let continuation = connections[connections.count - 1]
            onConnect?(connections.count)
            // 与生产连接一样提供独立取消，GET 挂起时也能立即终止事件生产者。
            return SSEConnection(events: stream, cancel: { continuation.finish() })
        }, sleep: sleep)
    }

    func emit(_ events: [SSEEvent], connection: Int? = nil, finish: Bool = false) {
        let index = connection ?? (connections.count - 1)
        guard connections.indices.contains(index) else { XCTFail("应先建立 mock SSE 连接"); return }
        for event in events { connections[index].yield(.success(event)) }
        if finish { connections[index].finish() }
    }

    func fail(_ error: APIError) {
        guard let connection = connections.last else { XCTFail("应先建立 mock SSE 连接"); return }
        connection.yield(.failure(error))
        connection.finish()
    }
}

/// Combine 在赋值前发布新值，断言直接检查回调参数；只 fulfill 一次，避免后续正常更新触发超额满足。
@MainActor
func chatSyncObserve(_ model: ChatHistoryModel, expectation: XCTestExpectation,
                     matches: @escaping ([ChatTurnState]) -> Bool) -> AnyCancellable {
    var fulfilled = false
    return model.$turns.sink { rows in
        if !fulfilled && matches(rows) { fulfilled = true; expectation.fulfill() }
    }
}

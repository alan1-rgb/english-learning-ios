import Foundation
import XCTest
@testable import EnglishLearning

let chatVoiceAudioID = "ba0bdf97-e15e-42b5-a044-20b2f70b27d2"

func chatTranscriptionFixture(status: String = "COMPLETED", text: String? = "I like coffee.",
                              audioID: String? = chatVoiceAudioID) -> [String: Any] {
    ["status": status, "transcript": text as Any? ?? NSNull(), "audioId": audioID as Any? ?? NSNull(),
     "audioUrl": "https://untrusted.invalid/audio", "pronunciationFeedback": "注意 coffee 的重音。",
     "pronunciationIssues": [["word": "coffee", "issue": "重音在首音节。", "severity": "medium"]]]
}

func chatTranscriptionValue(status: String = "COMPLETED", text: String? = "I like coffee.",
                            audioID: String? = chatVoiceAudioID) throws -> ChatTranscription {
    try JSONDecoder().decode(ChatTranscription.self, from: JSONSerialization.data(
        withJSONObject: chatTranscriptionFixture(status: status, text: text, audioID: audioID)
    ))
}

/// 每个测试有自己的录音目录和字节，失败与取消断言直接读取磁盘，不只检查布尔状态。
@MainActor
final class ChatVoiceTestRecorder: LessonRecordingDevice, ChatLivePreviewRecording {
    // 测试主动注入本地预览，与服务器最终结果故意不同，验证预览不会提前发送或写入草稿。
    var onPreview: ((String, String?) -> Void)?
    var onUpdate: ((TimeInterval, Float) -> Void)?
    var onPlaybackFinished: (() -> Void)?
    var onFailure: ((String) -> Void)?
    let directory: URL
    let bytes = Data([0, 255, 13, 10, 128, 65])
    var permission = true
    var permissionHandler: (() async -> Bool)?
    var startFails = false
    var stopFails = false
    var starts = 0
    var stops = 0
    var lastURL: URL?
    // 可与 onUpdate 故意给出不同读数，验证松手时不能使用过期波形采样时长。
    var currentDuration: TimeInterval?

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func requestPermission() async -> Bool {
        if let handler = permissionHandler { return await handler() }
        return permission
    }

    func start() throws -> URL {
        starts += 1
        if startFails { throw APIError.invalidResponse }
        let url = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
        try bytes.write(to: url)
        lastURL = url
        return url
    }

    func stop() throws {
        stops += 1
        if stopFails { throw APIError.invalidResponse }
    }
    func play(url: URL) throws {}
    func stopPlayback() {}
    func tick(_ elapsed: Double = 1.5, _ level: Float = 0.5) { onUpdate?(elapsed, level) }
    func cleanup() { try? FileManager.default.removeItem(at: directory) }
}

@MainActor
final class ChatVoiceTestService: ChatTranscribing {
    var calls: [(URL, ChatTranscriptionMode, Data)] = []
    var handler: (() async throws -> ChatTranscription)?
    func transcribe(fileURL: URL, mode: ChatTranscriptionMode) async throws -> ChatTranscription {
        calls.append((fileURL, mode, try Data(contentsOf: fileURL)))
        if let handler = handler { return try await handler() }
        return try chatTranscriptionValue()
    }
}

/// continuation 由测试显式放行，能稳定复现“离页后响应才到达”，不依赖 sleep 的机器时序。
@MainActor
final class ChatVoiceTestGate<Value> {
    let entered = XCTestExpectation(description: "异步操作已进入")
    private var continuation: CheckedContinuation<Value, Never>?
    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
    }
    func resolve(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}

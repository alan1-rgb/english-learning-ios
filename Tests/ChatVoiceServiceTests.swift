import Foundation
import XCTest
@testable import EnglishLearning

final class ChatTranscriptionTests: XCTestCase {
    func testFinalTextAndPronunciationAreSeparateAndOptionalFieldsCompatible() throws {
        let value = try chatTranscriptionValue()
        XCTAssertEqual(try value.text(for: .voice), "I like coffee.")
        XCTAssertEqual(value.pronunciationIssues.first?.word, "coffee")
        XCTAssertEqual(value.pronunciationFeedback, "注意 coffee 的重音。")
        for issues in [nil, NSNull(), []] as [Any?] {
            var fixture: [String: Any] = ["status": "COMPLETED", "transcript": "Hello", "audioId": chatVoiceAudioID]
            if let issues = issues { fixture["pronunciationIssues"] = issues }
            let parsed = try JSONDecoder().decode(ChatTranscription.self, from: JSONSerialization.data(withJSONObject: fixture))
            XCTAssertTrue(parsed.pronunciationIssues.isEmpty)
            XCTAssertNil(parsed.pronunciationFeedback)
            XCTAssertEqual(try parsed.text(for: .voice), "Hello")
        }
    }

    func testFailedUnknownEmptyAndInvalidAudioCannotBecomeVoiceTurn() throws {
        for status in ["FAILED", "UNAVAILABLE", "PROCESSING", "completed", "unknown"] {
            XCTAssertThrowsError(try chatTranscriptionValue(status: status).text(for: .voice))
        }
        for text in [nil, "", " \n ", String(repeating: "😀", count: 1_001)] {
            XCTAssertThrowsError(try chatTranscriptionValue(text: text).text(for: .voice))
        }
        for id in [nil, "", "../bad", "not-a-uuid"] {
            let value = try chatTranscriptionValue(audioID: id)
            XCTAssertThrowsError(try value.text(for: .voice))
            XCTAssertEqual(try value.text(for: .text), "I like coffee.", "转文字不需要发送附件 ID")
        }
        let long = String(repeating: "😀", count: 1_001)
        XCTAssertEqual(try chatTranscriptionValue(text: long).text(for: .text), long, "不能截断可编辑草稿")
        XCTAssertThrowsError(try JSONDecoder().decode(ChatTranscription.self, from: Data(#"{"status":3}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(ChatTranscription.self, from: Data(#"{"status":"COMPLETED","pronunciationIssues":"[]"}"#.utf8)))
    }
}

@MainActor
final class ChatVoiceServiceTests: XCTestCase {
    func testMultipartUsesBinaryBearerAndTextQueryWithoutUploadIdempotency() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let url = try recorder.start()
        for mode in [ChatTranscriptionMode.voice, .text] {
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/transcription")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.url?.query, mode == .text ? "mode=text" : nil)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
                XCTAssertNil(request.value(forHTTPHeaderField: "Idempotency-Key"))
                XCTAssertEqual(request.timeoutInterval, 90)
                let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
                let boundary = try XCTUnwrap(contentType.components(separatedBy: "boundary=").last)
                XCTAssertTrue(contentType.hasPrefix("multipart/form-data; boundary=ChatAudio-"))
                // 以 .mp4 文件名兼容旧后端，验证整个 multipart，确保本机 .m4a 没有被转码或改写。
                XCTAssertEqual(url.pathExtension, "m4a")
                var expected = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.mp4\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8)
                expected.append(recorder.bytes)
                expected.append(Data("\r\n--\(boundary)--\r\n".utf8))
                XCTAssertEqual(try requestBodyData(request), expected)
                return try chatJSON(chatTranscriptionFixture())
            }
            let result = try await chatTestService(harness).transcribe(fileURL: url, mode: mode)
            XCTAssertEqual(result.audioId, chatVoiceAudioID)
            XCTAssertEqual(try result.text(for: mode), "I like coffee.")
            XCTAssertEqual(harness.requests.count, 1)
            XCTAssertEqual(try Data(contentsOf: url), recorder.bytes)
        }
    }

    func testHTTPFailureDoesNotAutoRetryOrDeleteFile() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let url = try recorder.start()
        for status in [401, 413, 503] {
            let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: status) }
            do {
                _ = try await chatTestService(harness).transcribe(fileURL: url, mode: .voice)
                XCTFail("HTTP 错误必须抛出")
            } catch APIError.http(let code, _, _) { XCTAssertEqual(code, status) }
            catch { XCTFail("错误分类不符：\(error)") }
            XCTAssertEqual(harness.requests.count, 1)
            XCTAssertEqual(try Data(contentsOf: url), recorder.bytes)
        }
    }

    func testInvalidFilesRejectedBeforeNetwork() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let empty = recorder.directory.appendingPathComponent("empty.m4a")
        try Data().write(to: empty)
        let oversized = recorder.directory.appendingPathComponent("large.m4a")
        try Data(repeating: 0, count: ChatAudioMultipart.maximumBytes + 1).write(to: oversized)
        let harness = try NetworkTestHarness { _ in XCTFail("无效文件不应请求网络"); return MockHTTPResponse(statusCode: 500) }
        for url in [empty, oversized, recorder.directory, recorder.directory.appendingPathComponent("missing.m4a"), URL(string: "https://invalid.example/audio")!] {
            do {
                _ = try await chatTestService(harness).transcribe(fileURL: url, mode: .voice)
                XCTFail("无效文件应被拒绝")
            } catch {}
        }
        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oversized.path))
    }

    func testSessionChangeBlocksOldVoiceUpload() async throws {
        let recorder = try ChatVoiceTestRecorder()
        defer { recorder.cleanup() }
        let url = try recorder.start()
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in XCTFail("旧登录不能上传"); return MockHTTPResponse(statusCode: 500) }
        let service = chatTestService(harness, context: context)
        context.advance()
        do {
            _ = try await service.transcribe(fileURL: url, mode: .voice)
            XCTFail("应取消旧登录请求")
        } catch is CancellationError {} catch { XCTFail("应保留取消类型：\(error)") }
        XCTAssertTrue(harness.requests.isEmpty)
    }
}

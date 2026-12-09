import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 通过真实 APIClient 检查诊断和录音门控；不依赖麦克风授权，也不调用真实提供商。
@MainActor
final class ChatCapabilityTests: XCTestCase {
    func testLiveBackendContractAllowsVoiceEvenWhenVisionIsUnavailable() async throws {
        // 与 2u 实际 HTTP 200 响应字段一致，防止把 visionAvailable=false 误当成语音不可用。
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true {
                return try chatJSON(chatCapabilitiesFixture(transcription: true))
            }
            return try chatJSON(chatDetailFixture())
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await model.load()
        await model.refreshCapabilities()
        XCTAssertTrue(model.canRecordVoice)
        XCTAssertNil(model.voiceCapabilityMessage)
        XCTAssertNil(model.capabilities?.visionPending, "旧后端省略新增字段仍应兼容")
        XCTAssertFalse(model.canSelectImages)
    }

    func testUnavailableFlagsHaveDistinctReasonsAndRemainClosed() async throws {
        for (configured, transcription, reason) in [(false, true, "configured=false"), (true, false, "transcriptionAvailable=false")] {
            let harness = try NetworkTestHarness { request in
                if request.url?.path.hasSuffix("/capabilities") == true {
                    return try chatJSON(chatCapabilitiesFixture(configured: configured, transcription: transcription))
                }
                return try chatJSON(chatDetailFixture())
            }
            let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
            await model.load()
            await model.refreshCapabilities()
            XCTAssertFalse(model.canRecordVoice)
            XCTAssertTrue(model.voiceCapabilityMessage?.contains(reason) == true)
        }
    }

    func testHTTPFailureAndRetryRestoreRecordingWithoutLeakingServerBody() async throws {
        var fails = true
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true {
                if fails { return try chatJSON(["message": "private-upstream-detail"], statusCode: 503) }
                return try chatJSON(chatCapabilitiesFixture(transcription: true))
            }
            return try chatJSON(chatDetailFixture())
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        XCTAssertTrue(model.voiceCapabilityMessage?.contains("尚未检查") == true)
        await model.load()
        await model.refreshCapabilities()
        XCTAssertFalse(model.canRecordVoice)
        XCTAssertTrue(model.voiceCapabilityMessage?.contains("HTTP 503") == true)
        XCTAssertFalse(model.voiceCapabilityMessage?.contains("private-upstream-detail") == true)
        fails = false
        await model.refreshCapabilities()
        XCTAssertTrue(model.canRecordVoice)
        XCTAssertNil(model.voiceCapabilityMessage)
    }

    func testMalformedCapabilitiesNameMissingOrWrongTypedField() async throws {
        for value in [NSNull(), "true"] as [Any] {
            var payload = chatCapabilitiesFixture(transcription: true)
            payload["transcriptionAvailable"] = value
            let harness = try NetworkTestHarness { _ in try chatJSON(payload) }
            let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
            await model.refreshCapabilities()
            XCTAssertNil(model.capabilities)
            XCTAssertTrue(model.voiceCapabilityMessage?.contains("解码失败") == true)
            XCTAssertTrue(model.voiceCapabilityMessage?.contains("transcriptionAvailable") == true)
        }
        var payload = chatCapabilitiesFixture()
        payload.removeValue(forKey: "contextRounds")
        let harness = try NetworkTestHarness { _ in try chatJSON(payload) }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness))
        await model.refreshCapabilities()
        XCTAssertTrue(model.voiceCapabilityMessage?.contains("缺少字段：contextRounds") == true)
    }

    func testTimeoutAndAuthenticationDiagnosticsDoNotExposeUnderlyingDescriptions() {
        let underlying = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
                                 userInfo: [NSLocalizedDescriptionKey: "private-upstream-detail"])
        let timeout = ChatCapabilityDiagnostic.message(for: APIError.network(underlying))
        XCTAssertTrue(timeout.contains("超时"))
        XCTAssertTrue(timeout.contains("-1001"))
        XCTAssertFalse(timeout.contains("private-upstream-detail"))
        let login = ChatCapabilityDiagnostic.message(for: APIError.http(statusCode: 401, code: nil, message: "private-upstream-detail"))
        XCTAssertTrue(login.contains("重新登录"))
        XCTAssertFalse(login.contains("private-upstream-detail"))
    }

    func testPendingVisionRefreshDoesNotBlockRecordingAndEventuallyEnablesImages() async throws {
        let waiting = expectation(description: "看图刷新等待已开始")
        let ready = expectation(description: "看图能力已就绪")
        var continuation: CheckedContinuation<Void, Never>?
        var calls = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true {
                calls += 1
                var value = chatCapabilitiesFixture(transcription: true, vision: calls > 1)
                value["visionPending"] = calls == 1
                return try chatJSON(value)
            }
            return try chatJSON(chatDetailFixture())
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     waitForVision: {
            await withCheckedContinuation { continuation = $0; waiting.fulfill() }
        })
        defer { model.deactivate() }
        await model.load()
        let observation = model.$capabilities.sink { if $0?.visionAvailable == true { ready.fulfill() } }
        defer { observation.cancel() }
        await model.refreshCapabilities()
        await fulfillment(of: [waiting], timeout: 2)
        XCTAssertTrue(model.canRecordVoice, "看图等待期间语音必须立即可用")
        XCTAssertFalse(model.isCheckingCapabilities)
        XCTAssertFalse(model.canSelectImages)
        continuation?.resume()
        await fulfillment(of: [ready], timeout: 2)
        XCTAssertTrue(model.canRecordVoice)
        XCTAssertTrue(model.canSelectImages)
        XCTAssertEqual(calls, 2)
    }

    func testLeavingCancelsPendingVisionBeforeAnotherRequest() async throws {
        let waiting = expectation(description: "后台刷新已等待")
        let resumed = expectation(description: "取消后等待结束")
        var continuation: CheckedContinuation<Void, Never>?
        let harness = try NetworkTestHarness { _ in
            var value = chatCapabilitiesFixture(transcription: true)
            value["visionPending"] = true
            return try chatJSON(value)
        }
        let model = ChatHistoryModel(conversationId: chatTestConversationId, service: chatTestService(harness),
                                     waitForVision: {
            await withCheckedContinuation { continuation = $0; waiting.fulfill() }
            resumed.fulfill()
        })
        await model.refreshCapabilities()
        await fulfillment(of: [waiting], timeout: 2)
        model.deactivate()
        continuation?.resume()
        await fulfillment(of: [resumed], timeout: 2)
        // 已取消任务即使等待器迟到完成，也会在发请求前被 Task.checkCancellation 拦住。
        await Task.yield()
        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertFalse(model.isCheckingCapabilities)
    }
}

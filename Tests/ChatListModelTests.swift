import Foundation
import XCTest
@testable import EnglishLearning

@MainActor
final class ChatListModelTests: XCTestCase {
    func testEmptyListIsLoadedWithoutErrorAndDoesNotRequireCapabilities() async throws {
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations")
            return try chatJSON([] as [[String: Any]])
        }
        let model = ChatListModel(service: chatTestService(harness))
        XCTAssertFalse(model.hasLoaded)
        XCTAssertFalse(model.canOpenCreation, "能力尚未确认时不能新建")
        await model.refreshConversations()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertTrue(model.conversations.isEmpty)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testListErrorRetryAndRefreshPreserveRowsUntilReplacementArrives() async throws {
        var call = 0
        let harness = try NetworkTestHarness { _ in
            call += 1
            switch call {
            case 1, 3: return MockHTTPResponse(statusCode: 500)
            case 2: return try chatJSON([chatSummaryFixture(id: "old")])
            default: return try chatJSON([chatSummaryFixture(id: "new"), chatSummaryFixture(id: "old")])
            }
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.refreshConversations()
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNotNil(model.errorMessage)
        await model.refreshConversations()
        XCTAssertEqual(model.conversations.map(\.id), ["old"])
        XCTAssertNil(model.errorMessage)
        await model.refreshConversations()
        XCTAssertEqual(model.conversations.map(\.id), ["old"], "刷新失败不能丢掉已读列表")
        XCTAssertNotNil(model.errorMessage)
        await model.refreshConversations()
        XCTAssertEqual(model.conversations.map(\.id), ["new", "old"])
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(harness.requests.count, 4)
    }

    func testUnavailableAndFailedCapabilitiesDisableCreationButKeepHistory() async throws {
        for configuredResponse in [try chatJSON(chatCapabilitiesFixture(configured: false)), MockHTTPResponse(statusCode: 503)] {
            let harness = try NetworkTestHarness { request in
                if request.url?.path.hasSuffix("/capabilities") == true { return configuredResponse }
                XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations")
                return try chatJSON([chatSummaryFixture()])
            }
            let model = ChatListModel(service: chatTestService(harness))
            await model.refresh()
            XCTAssertTrue(model.hasLoaded)
            XCTAssertEqual(model.conversations.count, 1)
            XCTAssertNil(model.errorMessage)
            XCTAssertNotNil(model.capabilityMessage)
            XCTAssertFalse(model.canOpenCreation)
            XCTAssertFalse(model.canCreate)
            let detail = await model.createSelectedConversation()
            XCTAssertNil(detail)
            XCTAssertTrue(harness.requests.allSatisfy { $0.httpMethod == "GET" })
        }
    }

    func testOnlyConfiguredGatesCreationAndCapabilityRetryRecovers() async throws {
        var available = false
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true {
                return try chatJSON(chatCapabilitiesFixture(configured: available, transcription: false, vision: false))
            }
            return try chatJSON(chatScenariosFixture())
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.prepareCreation()
        XCTAssertFalse(model.canCreate)
        XCTAssertEqual(model.capabilityMessage, ChatListModel.unavailableMessage)
        available = true
        await model.refreshCapabilities()
        XCTAssertTrue(model.canOpenCreation)
        XCTAssertTrue(model.canCreate, "转写和看图不可用不妨碍选择场景新建")
        XCTAssertNil(model.capabilityMessage)
        XCTAssertEqual(model.selectedScenarioId, "free")
    }

    func testCapabilityFailureRevokesPreviouslyEnabledCreation() async throws {
        var fails = false
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true {
                return fails ? MockHTTPResponse(statusCode: 500) : try chatJSON(chatCapabilitiesFixture())
            }
            return try chatJSON(chatScenariosFixture())
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.prepareCreation()
        XCTAssertTrue(model.canCreate)
        fails = true
        await model.refreshCapabilities()
        XCTAssertNil(model.capabilities)
        XCTAssertFalse(model.canOpenCreation)
        XCTAssertFalse(model.canCreate)
        XCTAssertEqual(model.scenarios.count, 2)
    }

    func testEmptyFailedAndChangedScenarioListsGateSelection() async throws {
        var responses = 0
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("/capabilities") == true { return try chatJSON(chatCapabilitiesFixture()) }
            responses += 1
            switch responses {
            case 1: return try chatJSON([] as [[String: Any]])
            case 2: return MockHTTPResponse(statusCode: 500)
            case 3, 4: return try chatJSON(chatScenariosFixture())
            default: return try chatJSON([chatScenariosFixture()[0]])
            }
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.prepareCreation()
        XCTAssertTrue(model.hasLoadedScenarios)
        XCTAssertTrue(model.scenarios.isEmpty)
        XCTAssertNil(model.selectedScenarioId)
        XCTAssertFalse(model.canCreate)
        await model.refreshScenarios()
        XCTAssertNotNil(model.scenarioMessage)
        XCTAssertFalse(model.canCreate)
        await model.refreshScenarios()
        XCTAssertNil(model.scenarioMessage)
        XCTAssertEqual(model.scenarios.map(\.id), ["free", "coffee"])
        XCTAssertEqual(model.selectedScenarioId, "free")
        XCTAssertTrue(model.canCreate)
        model.selectScenario("coffee")
        model.selectScenario("not-returned-by-server")
        XCTAssertEqual(model.selectedScenarioId, "coffee", "不能选择服务器未返回的场景")
        await model.refreshScenarios()
        XCTAssertEqual(model.selectedScenarioId, "coffee", "刷新保留仍有效的选择")
        await model.refreshScenarios()
        XCTAssertEqual(model.selectedScenarioId, "free", "被移除的场景回退到当前首项")
    }

    func testCreateFailureRetryReusesKeyAndSuccessUsesNewKeyNextTime() async throws {
        var posts = 0
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "POST" {
                posts += 1
                if posts == 1 { return MockHTTPResponse(error: URLError(.networkConnectionLost)) }
                return try chatJSON(chatDetailFixture())
            }
            if request.url?.path.hasSuffix("/scenarios") == true { return try chatJSON(chatScenariosFixture()) }
            return try chatJSON(chatCapabilitiesFixture())
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.prepareCreation()
        let failed = await model.createSelectedConversation()
        XCTAssertNil(failed)
        XCTAssertNotNil(model.creationMessage)
        XCTAssertFalse(model.isCreating)
        XCTAssertTrue(model.canCreate)
        // 模拟关闭并重新打开选择器，失败键仍由 Tab 模型持有。
        await model.prepareCreation()
        let retried = await model.createSelectedConversation()
        XCTAssertEqual(retried?.id, chatTestConversationId)
        XCTAssertNil(model.creationMessage)
        let next = await model.createSelectedConversation()
        XCTAssertNotNil(next)
        let keys = harness.requests.filter { $0.httpMethod == "POST" }.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 3)
        XCTAssertEqual(keys[0], keys[1], "失败重试不能创建第二个会话")
        XCTAssertNotEqual(keys[1], keys[2], "成功后用户再次新建是另一项操作")
    }

    func testChangingScenarioUsesSeparateKeyAndReturningRecoversFailedAttempt() async throws {
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "POST" { return MockHTTPResponse(statusCode: 500) }
            if request.url?.path.hasSuffix("/scenarios") == true { return try chatJSON(chatScenariosFixture()) }
            return try chatJSON(chatCapabilitiesFixture())
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.prepareCreation()
        _ = await model.createSelectedConversation()
        model.selectScenario("coffee")
        _ = await model.createSelectedConversation()
        model.selectScenario("free")
        _ = await model.createSelectedConversation()
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        let keys = posts.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 3)
        XCTAssertNotEqual(keys[0], keys[1])
        XCTAssertEqual(keys[0], keys[2])
        let scenarioIds = try posts.map { request -> String in
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String])
            return try XCTUnwrap(body["scenarioId"])
        }
        XCTAssertEqual(scenarioIds, ["free", "coffee", "free"])
    }

    func testConfigurationLossDuringPostClosesEntryAndPreservesServerReason() async throws {
        let reason = "尚未配置 AI 对话，请联系部署者配置现有 AI 通道；历史仍可回看和删除"
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "POST" { return try chatJSON(["code": "AI_NOT_CONFIGURED", "message": reason], statusCode: 503) }
            if request.url?.path.hasSuffix("/scenarios") == true { return try chatJSON(chatScenariosFixture()) }
            return try chatJSON(chatCapabilitiesFixture())
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.prepareCreation()
        let detail = await model.createSelectedConversation()
        XCTAssertNil(detail)
        XCTAssertEqual(model.creationMessage, reason)
        XCTAssertFalse(model.canCreate)
        XCTAssertNil(model.capabilities)
    }

    func testDuplicateCreationIsBlockedAndCancellationKeepsRetryKey() async throws {
        let started = expectation(description: "创建已发出，等待取消")
        var shouldHold = true
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "POST" {
                if shouldHold {
                    started.fulfill()
                    return MockHTTPResponse(keepsConnectionOpen: true)
                }
                return try chatJSON(chatDetailFixture())
            }
            if request.url?.path.hasSuffix("/scenarios") == true { return try chatJSON(chatScenariosFixture()) }
            return try chatJSON(chatCapabilitiesFixture())
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.prepareCreation()
        let first = Task { await model.createSelectedConversation() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isCreating)
        model.selectScenario("coffee")
        XCTAssertEqual(model.selectedScenarioId, "free", "创建中锁定场景")
        let duplicate = await model.createSelectedConversation()
        XCTAssertNil(duplicate)
        XCTAssertEqual(harness.requests.filter { $0.httpMethod == "POST" }.count, 1)
        first.cancel()
        _ = await first.value
        XCTAssertFalse(model.isCreating)
        XCTAssertNil(model.creationMessage)
        shouldHold = false
        let recovered = await model.createSelectedConversation()
        XCTAssertNotNil(recovered)
        let keys = harness.requests.filter { $0.httpMethod == "POST" }.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
        XCTAssertEqual(keys.count, 2)
        XCTAssertEqual(keys[0], keys[1])
    }

    func testRefreshCanReplaceInFlightListAndOldCancellationCannotEraseNewRows() async throws {
        let started = expectation(description: "旧列表读取已挂起")
        var calls = 0
        let harness = try NetworkTestHarness { _ in
            calls += 1
            if calls == 1 {
                started.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true)
            }
            return try chatJSON([chatSummaryFixture(id: "created")])
        }
        let model = ChatListModel(service: chatTestService(harness))
        let old = Task { await model.refreshConversations() }
        await fulfillment(of: [started], timeout: 2)
        await model.refreshConversations()
        old.cancel()
        await old.value
        XCTAssertEqual(model.conversations.map(\.id), ["created"])
        XCTAssertTrue(model.hasLoaded)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
    }

    func testCancelledInitialLoadCanRetryWithoutBecomingEmptySuccess() async throws {
        let context = SessionContext()
        let harness = try NetworkTestHarness { _ in try chatJSON([] as [[String: Any]]) }
        let model = ChatListModel(service: chatTestService(harness, context: context))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await model.refreshConversations()
        }
        await cancelled.value
        XCTAssertFalse(model.hasLoaded)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isLoading)
        await model.refreshConversations()
        XCTAssertTrue(model.hasLoaded)
        XCTAssertTrue(model.conversations.isEmpty)
    }
}

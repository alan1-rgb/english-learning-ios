import Foundation
import XCTest
@testable import EnglishLearning

/// 状态测试仍穿过真实服务和 APIClient；只在 URLProtocol 层提供响应，不伪造模型的内部状态。
@MainActor
final class SettingsModelTests: XCTestCase {
    func testInitialRefreshSelectsPendingWithoutLocallyApplyingExpiredTimezone() async throws {
        let expected = settingsUser(pending: "Europe/London", effectiveAt: "2000-01-01T00:00:00Z")
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.httpMethod, "GET")
            return try settingsResponse(expected)
        }
        let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
        XCTAssertNil(model.user)
        XCTAssertTrue(model.needsRefresh)
        XCTAssertFalse(model.canSave)
        await model.save()
        XCTAssertTrue(harness.requests.isEmpty, "尚未取得版本时不能提交")
        await model.refresh()
        XCTAssertEqual(model.user, expected)
        XCTAssertEqual(model.selectedTimezone, "Europe/London")
        XCTAssertEqual(model.user?.timezone, "Asia/Shanghai")
        XCTAssertEqual(model.user?.pendingNotice, "待生效时区：Europe/London\n生效时间（服务端）：2000-01-01T00:00:00Z")
        XCTAssertFalse(model.needsRefresh)
        XCTAssertFalse(model.canSave, "未改变已有待生效选择时，不应重复提交")
        XCTAssertFalse(model.isBusy)
        XCTAssertNil(model.errorMessage)
        model.selectedTimezone = ""
        XCTAssertFalse(model.canSave)
        model.selectedTimezone = "UTC"
        XCTAssertTrue(model.canSave)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func testSuccessfulSaveReplacesWholeSnapshotWithoutIncrementingVersionOrApplyingDraft() async throws {
        let original = settingsUser(version: 10)
        // 回执故意改变所有账号字段，并把版本跳到 93；不能只修改旧快照中的某几个字段。
        let receipt = settingsUser(
            id: "9007199254740995", username: "alice-renamed", timezone: "Pacific/Auckland",
            dailyNewLimit: 37, version: 93, pending: "Europe/Paris", effectiveAt: "2031-05-01T00:00:00+12:00"
        )
        let script = SettingsRequestScript([
            { _ in try settingsResponse(original) },
            { request in
                try assertSettingsPATCH(request, timezone: "America/New_York", version: 10)
                return try settingsResponse(receipt)
            }
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
        await model.refresh()
        model.selectedTimezone = "America/New_York"
        XCTAssertEqual(model.user, original, "编辑草稿不会改变已确认的账号快照")
        await model.save()
        XCTAssertEqual(model.user, receipt)
        XCTAssertEqual(model.user?.settingsVersion, 93)
        XCTAssertEqual(model.user?.timezone, "Pacific/Auckland")
        XCTAssertEqual(model.selectedTimezone, "Europe/Paris", "选择也必须以回执为准，不能继续保留旧草稿")
        XCTAssertEqual(model.statusMessage, "时区变更已保存，将按服务端返回的时间生效。")
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.needsRefresh)
        XCTAssertFalse(model.canSave)
        XCTAssertFalse(model.isBusy)
        await model.save()
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testSelectingCurrentEffectiveTimezoneCancelsPendingChange() async throws {
        let original = settingsUser(version: 5, pending: "Europe/London", effectiveAt: "2031-01-01T00:00:00Z")
        let receipt = settingsUser(version: 8)
        let script = SettingsRequestScript([
            { _ in try settingsResponse(original) },
            { request in
                try assertSettingsPATCH(request, timezone: "Asia/Shanghai", version: 5)
                return try settingsResponse(receipt)
            }
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
        await model.refresh()
        model.selectedTimezone = "Asia/Shanghai"
        XCTAssertTrue(model.canSave, "选择当前有效时区是取消待生效修改的合法操作")
        await model.save()
        XCTAssertEqual(model.user, receipt)
        XCTAssertNil(model.user?.pendingNotice)
        XCTAssertEqual(model.selectedTimezone, "Asia/Shanghai")
        XCTAssertEqual(model.statusMessage, "账号设置已保存，当前以服务端返回的时区为准。")
        XCTAssertFalse(model.canSave)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "PATCH"])
    }

    func testConflictWithOrWithoutCodeOnlyRefreshesOnceAndResetsDraft() async throws {
        // 空正文 409 没有业务 code，也必须走相同的冲突处理，不能依赖 JSON 错误码。
        for body in [Data(#"{"code":"SETTINGS_VERSION_CONFLICT","message":"版本冲突"}"#.utf8), Data()] {
            let latest = settingsUser(version: 61, pending: "Asia/Tokyo", effectiveAt: "2031-02-01T00:00:00Z")
            let script = SettingsRequestScript([
                { _ in try settingsResponse(settingsUser(version: 4)) },
                { request in
                    try assertSettingsPATCH(request, timezone: "Europe/London", version: 4)
                    return MockHTTPResponse(statusCode: 409, chunks: [body])
                },
                { request in
                    XCTAssertEqual(request.httpMethod, "GET")
                    XCTAssertEqual(request.url?.path, "/api/v1/me")
                    return try settingsResponse(latest)
                }
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
            await model.refresh()
            model.selectedTimezone = "Europe/London"
            await model.save()
            XCTAssertTrue(model.conflictDetected, "刷新成功后仍要保留冲突提示，让用户知道草稿被重置")
            XCTAssertEqual(model.user, latest)
            XCTAssertEqual(model.selectedTimezone, "Asia/Tokyo")
            XCTAssertFalse(model.needsRefresh)
            XCTAssertFalse(model.canSave)
            XCTAssertNil(model.statusMessage, "冲突不能伪装成保存成功")
            XCTAssertNil(model.errorMessage)
            await model.save()
            XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "PATCH", "GET"], "自动 GET 后不能重放旧 PATCH")
        }
    }

    func testConflictRefreshFailureRequiresManualRefreshAndNewSelectionUsingFreshVersion() async throws {
        let latest = settingsUser(version: 9_007_199_254_741_017, pending: "Asia/Tokyo")
        let receipt = settingsUser(version: 9_007_199_254_741_039, pending: "Europe/Paris")
        let script = SettingsRequestScript([
            { _ in try settingsResponse(settingsUser(version: 7)) },
            { request in
                try assertSettingsPATCH(request, timezone: "Europe/London", version: 7)
                return MockHTTPResponse(statusCode: 409)
            },
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return MockHTTPResponse(statusCode: 503)
            },
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return try settingsResponse(latest)
            },
            { request in
                try assertSettingsPATCH(request, timezone: "Europe/Paris", version: latest.settingsVersion)
                return try settingsResponse(receipt)
            }
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
        await model.refresh()
        model.selectedTimezone = "Europe/London"
        await model.save()
        XCTAssertTrue(model.conflictDetected)
        XCTAssertEqual(model.errorMessage, "账号设置已被其他设备修改，但最新设置读取失败。请刷新后重新选择时区。")
        XCTAssertTrue(model.needsRefresh)
        model.selectedTimezone = "UTC"
        XCTAssertFalse(model.canSave)
        await model.save()
        XCTAssertEqual(harness.requests.count, 3, "冲突后的 GET 失败不能解锁旧版本保存")
        await model.refresh()
        XCTAssertEqual(model.user, latest)
        XCTAssertEqual(model.selectedTimezone, "Asia/Tokyo")
        XCTAssertFalse(model.needsRefresh)
        XCTAssertFalse(model.canSave)
        XCTAssertNil(model.errorMessage)
        await model.save()
        XCTAssertEqual(harness.requests.count, 4, "必须由用户重新选择，刷新本身不能提交")
        model.selectedTimezone = "Europe/Paris"
        XCTAssertTrue(model.canSave)
        await model.save()
        XCTAssertEqual(model.user, receipt)
        XCTAssertFalse(model.conflictDetected)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "PATCH", "GET", "GET", "PATCH"])
    }

    func testReadFailuresBlockSavingBothWithoutSnapshotAndWithOldVersion() async throws {
        // HTTP、传输和解码失败是不同入口；有旧快照时也不能继续拿旧版本写入。
        let failures = [
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(error: URLError(.notConnectedToInternet)),
            MockHTTPResponse(chunks: [Data("{}".utf8)])
        ]
        for loaded in [false, true] {
            for failure in failures {
                var steps: [MockURLProtocol.Handler] = []
                if loaded { steps.append { _ in try settingsResponse(settingsUser(version: 12)) } }
                steps.append { _ in failure }
                let script = SettingsRequestScript(steps)
                let harness = try NetworkTestHarness(handler: script.handle)
                let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
                if loaded { await model.refresh() }
                model.selectedTimezone = "Europe/London"
                await model.refresh()
                XCTAssertEqual(model.errorMessage, "账号设置读取失败，请检查网络后刷新。")
                XCTAssertTrue(model.needsRefresh)
                XCTAssertFalse(model.isBusy)
                XCTAssertFalse(model.canSave)
                if loaded { XCTAssertEqual(model.user?.settingsVersion, 12) }
                else { XCTAssertNil(model.user) }
                model.selectedTimezone = "UTC"
                await model.save()
                XCTAssertEqual(harness.requests.count, loaded ? 2 : 1)
                XCTAssertTrue(harness.requests.allSatisfy { $0.httpMethod == "GET" })
            }
        }
    }

    func testSaveFailuresNeverRetryOldVersionUntilSuccessfulRefresh() async throws {
        for failure in [
            MockHTTPResponse(statusCode: 503),
            MockHTTPResponse(error: URLError(.networkConnectionLost)),
            MockHTTPResponse(chunks: [Data("{}".utf8)])
        ] {
            let original = settingsUser(version: 18)
            let script = SettingsRequestScript([
                { _ in try settingsResponse(original) },
                { request in
                    try assertSettingsPATCH(request, timezone: "Europe/London", version: 18)
                    return failure
                },
                { _ in try settingsResponse(settingsUser(version: 29)) },
                { request in
                    try assertSettingsPATCH(request, timezone: "UTC", version: 29)
                    return try settingsResponse(settingsUser(timezone: "UTC", version: 42))
                }
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
            await model.refresh()
            model.selectedTimezone = "Europe/London"
            await model.save()
            XCTAssertEqual(model.user, original)
            XCTAssertEqual(model.errorMessage, "保存未确认，请刷新账号设置后重试。")
            XCTAssertNil(model.statusMessage)
            XCTAssertTrue(model.needsRefresh)
            XCTAssertFalse(model.isBusy)
            XCTAssertFalse(model.conflictDetected)
            model.selectedTimezone = "UTC"
            XCTAssertFalse(model.canSave)
            await model.save()
            XCTAssertEqual(harness.requests.count, 2)
            await model.refresh()
            XCTAssertNil(model.errorMessage)
            XCTAssertFalse(model.canSave, "刷新会把草稿重置为服务端值")
            model.selectedTimezone = "UTC"
            await model.save()
            XCTAssertEqual(model.user?.settingsVersion, 42)
            XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "PATCH", "GET", "PATCH"])
        }
    }

    func testInFlightRefreshExcludesOtherOperationsAndCancellationRequiresNewVersion() async throws {
        // 共用下面的流程，但分别保留 GET 和 PATCH 两个测试名，便于定位是哪种操作没有释放状态。
        try await assertCancellationAndMutualExclusion(saving: false)
    }

    func testInFlightSaveExcludesOtherOperationsAndCancellationRequiresNewVersion() async throws {
        try await assertCancellationAndMutualExclusion(saving: true)
    }

    func testAlreadyCancelledReadAndSaveCannotSendOrLeaveOldVersionWritable() async throws {
        for saving in [false, true] {
            let harness = try NetworkTestHarness { _ in try settingsResponse(settingsUser(version: 11)) }
            let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
            await model.refresh()
            model.selectedTimezone = "Europe/London"
            let task = Task {
                // 让任务先取消自己再调用模型，确定性覆盖“页面刚离开，工作尚未开始”的情况。
                withUnsafeCurrentTask { $0?.cancel() }
                if saving { await model.save() }
                else { await model.refresh() }
            }
            await task.value
            XCTAssertTrue(model.needsRefresh)
            XCTAssertFalse(model.canSave)
            XCTAssertFalse(model.isBusy)
            XCTAssertNil(model.errorMessage, "用户取消不应显示网络失败")
            XCTAssertNil(model.statusMessage)
            model.selectedTimezone = "UTC"
            await model.save()
            XCTAssertEqual(harness.requests.count, 1)
        }
    }

    func testConflictRecoveryGETKeepsSaveLockAndCancellationCannotUnlockOldVersion() async throws {
        let started = expectation(description: "冲突后的 GET 已进入网络")
        let stopped = expectation(description: "取消冲突恢复会关闭连接")
        let script = SettingsRequestScript([
            { _ in try settingsResponse(settingsUser(version: 3)) },
            { request in
                try assertSettingsPATCH(request, timezone: "Europe/London", version: 3)
                return MockHTTPResponse(statusCode: 409)
            },
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                started.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            }
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
        await model.refresh()
        model.selectedTimezone = "Europe/London"
        let task = Task { await model.save() }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.conflictDetected)
        XCTAssertTrue(model.isSaving)
        XCTAssertTrue(model.isBusy)
        XCTAssertFalse(model.canSave)
        await model.refresh()
        await model.save()
        XCTAssertEqual(harness.requests.count, 3, "恢复中的 GET 仍属于保存事务，不允许插入其他读写")
        task.cancel()
        await task.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(model.needsRefresh)
        XCTAssertTrue(model.conflictDetected)
        XCTAssertNil(model.errorMessage)
        model.selectedTimezone = "UTC"
        await model.save()
        XCTAssertEqual(harness.requests.count, 3)
    }

    func testAccountSwitchDiscardsInFlightGETAndPATCHResults() async throws {
        for saving in [false, true] {
            let context = SessionContext()
            let store = InMemoryTokenStore(token: "account-a")
            let original = settingsUser(version: 9)
            let late = settingsUser(username: "late-old-account", timezone: "Europe/London", version: 90)
            let fresh = settingsUser(id: "2", username: "bob", timezone: "UTC", version: 6)
            let script = SettingsRequestScript([
                { _ in try settingsResponse(original) },
                { request in
                    if saving {
                        try assertSettingsPATCH(request, timezone: "Europe/London", version: 9, token: "account-a")
                    } else {
                        XCTAssertEqual(request.httpMethod, "GET")
                        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-a")
                    }
                    // 请求已进入传输层才换代；仍返回完整成功响应，验证丢弃结果而不是只测试取消网络。
                    context.advance()
                    return try settingsResponse(late)
                },
                { request in
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
                    return try settingsResponse(fresh)
                }
            ])
            let harness = try NetworkTestHarness(handler: script.handle)
            let client = settingsTestClient(harness, context: context, store: store)
            let old = SettingsModel(service: SettingsService(client: client))
            await old.refresh()
            old.selectedTimezone = "Europe/London"
            if saving { await old.save() }
            else { await old.refresh() }
            XCTAssertEqual(old.user, original, "迟到响应不能替换页面上最后一次确认的快照")
            XCTAssertTrue(old.needsRefresh)
            XCTAssertFalse(old.canSave)
            XCTAssertNil(old.statusMessage)
            XCTAssertNil(old.errorMessage)
            await store.setToken("account-b")
            await old.refresh()
            await old.save()
            XCTAssertEqual(harness.requests.count, 2)
            let new = SettingsModel(service: SettingsService(client: client))
            await new.refresh()
            XCTAssertEqual(new.user, fresh)
            XCTAssertEqual(old.user, original)
            XCTAssertEqual(harness.requests.count, 3)
        }
    }

    func testLoadedOldModelCannotSaveAfterSwitchAndNewModelUsesNewAccountVersion() async throws {
        let context = SessionContext()
        let store = InMemoryTokenStore(token: "account-a")
        let script = SettingsRequestScript([
            { _ in try settingsResponse(settingsUser(version: 44)) },
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer account-b")
                return try settingsResponse(settingsUser(id: "2", username: "bob", version: 71))
            },
            { request in
                try assertSettingsPATCH(request, timezone: "UTC", version: 71, token: "account-b")
                return try settingsResponse(settingsUser(id: "2", username: "bob", timezone: "UTC", version: 83))
            }
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let client = settingsTestClient(harness, context: context, store: store)
        let old = SettingsModel(service: SettingsService(client: client))
        await old.refresh()
        old.selectedTimezone = "Europe/London"
        context.advance()
        await store.setToken("account-b")
        await old.save()
        XCTAssertTrue(old.needsRefresh)
        XCTAssertFalse(old.canSave)
        XCTAssertNil(old.statusMessage)
        await old.refresh()
        XCTAssertEqual(harness.requests.count, 1)
        let new = SettingsModel(service: SettingsService(client: client))
        await new.refresh()
        new.selectedTimezone = "UTC"
        await new.save()
        XCTAssertEqual(new.user?.username, "bob")
        XCTAssertEqual(new.user?.settingsVersion, 83)
        XCTAssertEqual(harness.requests.count, 3)
    }

    func testLocalTTSPreferencesStayIsolatedPersistLocallyAndNeverEnterSettingsPATCH() async throws {
        let suite = "SettingsModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let script = SettingsRequestScript([
            { _ in try settingsResponse(settingsUser(version: 8)) },
            { request in
                // 严格键集合也会拒绝 lookAhead、pronunciationAccent 或其他本地字段。
                try assertSettingsPATCH(request, timezone: "UTC", version: 8)
                return try settingsResponse(settingsUser(timezone: "UTC", version: 13))
            }
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
        let preferences = TTSReadingPreferences(defaults: defaults, origin: harness.baseURL.absoluteString)
        preferences.activate(username: "alice", token: "alice-token")
        preferences.lookAhead = true
        preferences.pronunciationAccent = .uk
        XCTAssertTrue(harness.requests.isEmpty, "改本地朗读开关和口音不应发出账号设置请求")
        preferences.activate(username: "bob", token: "bob-token")
        XCTAssertFalse(preferences.lookAhead)
        XCTAssertEqual(preferences.pronunciationAccent, .us)
        preferences.activate(username: "alice", token: "alice-new-token")
        XCTAssertTrue(preferences.lookAhead)
        XCTAssertEqual(preferences.pronunciationAccent, .uk)
        let otherOrigin = TTSReadingPreferences(defaults: defaults, origin: "https://other.example.invalid")
        otherOrigin.activate(username: "alice", token: "alice-new-token")
        XCTAssertFalse(otherOrigin.lookAhead)
        XCTAssertEqual(otherOrigin.pronunciationAccent, .us)
        await model.refresh()
        preferences.lookAhead = false
        preferences.lookAhead = true
        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertFalse(model.canSave, "本地偏好变化不构成时区草稿变化")
        model.selectedTimezone = "UTC"
        await model.save()
        let restored = TTSReadingPreferences(defaults: defaults, origin: harness.baseURL.absoluteString)
        restored.restore(token: "alice-new-token")
        XCTAssertTrue(restored.lookAhead, "服务端快照替换后，本地持久化偏好仍存在")
        XCTAssertEqual(restored.pronunciationAccent, .uk)
        XCTAssertEqual(model.user?.settingsVersion, 13)
        XCTAssertEqual(harness.requests.map(\.httpMethod), ["GET", "PATCH"])
    }

    /// 保持连接使请求真正停在 await 上，再尝试重复读写；用期望通知同步，不使用 sleep 猜时间。
    /// 取消后再次选择仍不能保存，只有成功 GET 到新版本，后续 PATCH 才能使用该版本。
    private func assertCancellationAndMutualExclusion(saving: Bool) async throws {
        let started = expectation(description: "待取消的设置请求已开始")
        let stopped = expectation(description: "取消后 mock 连接已关闭")
        let original = settingsUser(version: 15)
        let script = SettingsRequestScript([
            { _ in try settingsResponse(original) },
            { request in
                if saving { try assertSettingsPATCH(request, timezone: "Europe/London", version: 15) }
                else { XCTAssertEqual(request.httpMethod, "GET") }
                started.fulfill()
                return MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() })
            },
            { request in
                XCTAssertEqual(request.httpMethod, "GET")
                return try settingsResponse(settingsUser(version: 27))
            },
            { request in
                try assertSettingsPATCH(request, timezone: "UTC", version: 27)
                return try settingsResponse(settingsUser(timezone: "UTC", version: 35))
            }
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let model = SettingsModel(service: SettingsService(client: settingsTestClient(harness)))
        await model.refresh()
        model.selectedTimezone = "Europe/London"
        let task = Task {
            if saving { await model.save() }
            else { await model.refresh() }
        }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(model.isBusy)
        XCTAssertEqual(model.isSaving, saving)
        XCTAssertEqual(model.isRefreshing, !saving)
        XCTAssertFalse(model.canSave)
        await model.save()
        await model.refresh()
        XCTAssertEqual(harness.requests.count, 2, "忙碌期间重复保存和刷新都不能发请求")
        task.cancel()
        await task.value
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(model.user, original)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(model.needsRefresh)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.statusMessage)
        model.selectedTimezone = "UTC"
        XCTAssertFalse(model.canSave)
        await model.save()
        XCTAssertEqual(harness.requests.count, 2)
        await model.refresh()
        XCTAssertFalse(model.needsRefresh)
        XCTAssertFalse(model.canSave)
        model.selectedTimezone = "UTC"
        await model.save()
        XCTAssertEqual(model.user?.settingsVersion, 35)
        XCTAssertEqual(harness.requests.map(\.httpMethod), saving ? ["GET", "PATCH", "GET", "PATCH"] : ["GET", "GET", "GET", "PATCH"])
    }
}

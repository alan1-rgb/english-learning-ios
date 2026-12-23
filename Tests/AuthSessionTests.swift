import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实 APIClient 和 URLProtocol mock 验证状态转换，不访问部署环境，也不保存固定凭据。
@MainActor
final class AuthSessionTests: XCTestCase {
    private func makeSession(store: any SessionTokenStore, harness: NetworkTestHarness) -> AuthSession {
        let context = SessionContext()
        let client = APIClient(
            tokenStore: store,
            session: harness.session,
            // 网络层通用测试的 baseURL 带 /api/v1；AuthService 则使用包含版本的完整相对路径。
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(), sessionContext: context
        )
        return AuthSession(tokenStore: store, service: AuthService(client: client), sessionContext: context)
    }

    private func makeToken() -> String {
        // 生成符合后端长度/字符规则的随机测试值，不在仓库中放入可用 token。
        String((UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").prefix(43))
    }

    private func loginData(token: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "token": token, "tokenType": "Bearer", "expiresAt": "2027-01-04T12:34:56.123Z"
        ])
    }

    func testStartupWithAndWithoutTokenMakesNoNetworkRequest() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("启动不应请求服务器")
            return MockHTTPResponse()
        }
        for token in [nil, makeToken()] {
            let session = makeSession(store: InMemoryTokenStore(token: token), harness: harness)
            XCTAssertEqual(session.phase, .restoring)
            await session.restore()
            XCTAssertEqual(session.phase, token == nil ? .signedOut : .signedIn)
            await session.restore()
        }
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testLoginSuccessPersistsTokenAndSendsJSONContract() async throws {
        let token = makeToken()
        let data = try loginData(token: token)
        let password = " \(UUID().uuidString) "
        let harness = try NetworkTestHarness { request in
            XCTAssertEqual(request.url?.path, "/api/v1/auth/token-login")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertFalse(request.httpShouldHandleCookies)
            let body = try JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String]
            XCTAssertEqual(body, ["username": "learner", "password": password])
            return MockHTTPResponse(chunks: [data])
        }
        let store = InMemoryTokenStore()
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        await session.login(username: " learner ", password: password)
        XCTAssertEqual(session.phase, .signedIn)
        XCTAssertFalse(session.isSubmitting)
        XCTAssertNil(session.errorMessage)
        let saved = try await store.readToken()
        XCTAssertEqual(saved, token)
        XCTAssertEqual(harness.requests.count, 1)
    }

    func test401ShowsExactMessageAndAllowsRetry() async throws {
        let token = makeToken()
        let success = try loginData(token: token)
        let harness = try NetworkTestHarness { request in
            let body = try JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: String]
            if body?["username"] == "wrong-user" {
                return MockHTTPResponse(statusCode: 401, chunks: [Data(
                    #"{"code":"INVALID_CREDENTIALS","message":"登录名或密码不正确","requestId":"test"}"#.utf8
                )])
            }
            return MockHTTPResponse(chunks: [success])
        }
        let store = InMemoryTokenStore()
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        await session.login(username: "wrong-user", password: UUID().uuidString)
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertEqual(session.errorMessage, "用户名或密码不正确")
        XCTAssertFalse(session.isSubmitting)
        let absent = await store.accessToken()
        XCTAssertNil(absent)
        await session.login(username: "learner", password: UUID().uuidString)
        XCTAssertEqual(session.phase, .signedIn)
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(harness.requests.count, 2)
    }

    func testNetworkHTTPAndMalformedSuccessFailuresStaySignedOut() async throws {
        let responses: [MockHTTPResponse] = [
            MockHTTPResponse(statusCode: 500),
            MockHTTPResponse(error: URLError(.notConnectedToInternet)),
            MockHTTPResponse(chunks: [Data("not-json".utf8)]),
            MockHTTPResponse(chunks: [try loginData(token: "")]),
            MockHTTPResponse(chunks: [Data(#"{"tokenType":"Bearer"}"#.utf8)])
        ]
        for response in responses {
            let harness = try NetworkTestHarness { _ in response }
            let store = InMemoryTokenStore()
            let session = makeSession(store: store, harness: harness)
            await session.restore()
            await session.login(username: "learner", password: UUID().uuidString)
            XCTAssertEqual(session.phase, .signedOut)
            XCTAssertEqual(session.errorMessage, "登录失败，请检查网络后重试。")
            XCTAssertFalse(session.isSubmitting)
            let saved = await store.accessToken()
            XCTAssertNil(saved)
        }
    }

    func testEmptyFieldsDoNotSendRequest() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("空表单不能提交")
            return MockHTTPResponse()
        }
        let session = makeSession(store: InMemoryTokenStore(), harness: harness)
        await session.restore()
        await session.login(username: " \n", password: UUID().uuidString)
        await session.login(username: "learner", password: "")
        XCTAssertEqual(session.errorMessage, "请输入用户名和密码")
        XCTAssertFalse(session.isSubmitting)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testLoadingRejectsDuplicateAndCancellationResetsState() async throws {
        let started = expectation(description: "首个登录请求已到达 mock")
        let harness = try NetworkTestHarness { _ in
            started.fulfill()
            return MockHTTPResponse(keepsConnectionOpen: true)
        }
        let store = InMemoryTokenStore()
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        let first = Task { await session.login(username: "learner", password: UUID().uuidString) }
        // 用 expectation 而非 sleep 等待，确保断言时请求确实停留在加载状态。
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(session.isSubmitting)
        await session.login(username: "learner", password: UUID().uuidString)
        XCTAssertEqual(harness.requests.count, 1)
        first.cancel()
        await first.value
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertFalse(session.isSubmitting)
        XCTAssertNil(session.errorMessage)
        let saved = await store.accessToken()
        XCTAssertNil(saved)
    }

    func testPersistenceFailureDoesNotEnterMainScreen() async throws {
        let data = try loginData(token: makeToken())
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(chunks: [data]) }
        let store = FailingSessionTokenStore()
        await store.setFailWrites(true)
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        await session.login(username: "learner", password: UUID().uuidString)
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertEqual(session.errorMessage, "无法保存登录信息，请重试。")
        XCTAssertFalse(session.isSubmitting)
        let saved = await store.accessToken()
        XCTAssertNil(saved)
    }

    func testLogout204AndServerFailureBothClearLocalToken() async throws {
        for status in [204, 500, 401] {
            let token = makeToken()
            let harness = try NetworkTestHarness { request in
                XCTAssertEqual(request.url?.path, "/api/v1/auth/token-logout")
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
                return MockHTTPResponse(statusCode: status)
            }
            let store = InMemoryTokenStore(token: token)
            let session = makeSession(store: store, harness: harness)
            await session.restore()
            await session.logout()
            XCTAssertEqual(session.phase, .signedOut)
            XCTAssertFalse(session.isSigningOut)
            let saved = await store.accessToken()
            XCTAssertNil(saved)
            if status == 204 { XCTAssertNil(session.errorMessage) }
            else { XCTAssertEqual(session.errorMessage, "已退出此设备；服务器会话注销未确认。") }
        }
    }

    func testOfflineLogoutStillClearsLocalToken() async throws {
        let harness = try NetworkTestHarness { _ in throw URLError(.notConnectedToInternet) }
        let store = InMemoryTokenStore(token: makeToken())
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        await session.logout()
        let saved = await store.accessToken()
        XCTAssertNil(saved)
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertFalse(session.isSigningOut)
    }

    func testUnauthorizedClearsSessionButIgnoresPreviousTokenAndLoginRequests() async throws {
        let harness = try NetworkTestHarness { _ in
            XCTFail("401 清理不应再调用登出接口")
            return MockHTTPResponse()
        }
        let token = makeToken()
        let store = InMemoryTokenStore(token: token)
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        await session.handleUnauthorized(UnauthorizedRequest(authorization: nil, sessionIdentifier: session.sessionIdentifier, isLoginRequest: true))
        await session.handleUnauthorized(UnauthorizedRequest(authorization: "Bearer \(makeToken())", sessionIdentifier: session.sessionIdentifier))
        XCTAssertEqual(session.phase, .signedIn)
        await session.handleUnauthorized(UnauthorizedRequest(authorization: "Bearer \(token)", sessionIdentifier: session.sessionIdentifier))
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertEqual(session.errorMessage, "登录已过期，请重新登录。")
        let saved = await store.accessToken()
        XCTAssertNil(saved)
        await session.handleUnauthorized(UnauthorizedRequest(authorization: "Bearer \(token)", sessionIdentifier: session.sessionIdentifier))
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testDeleteFailureBlocksAccessAndCanRetry() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse(statusCode: 204) }
        let store = FailingSessionTokenStore(token: makeToken())
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        await store.setFailWrites(true)
        await session.logout()
        XCTAssertEqual(session.phase, .storageFailure)
        XCTAssertNotNil(session.errorMessage)
        // 删除失败没有伪报成功，仍能在测试存储里读到原值。
        let remaining = await store.accessToken()
        XCTAssertNotNil(remaining)
        await store.setFailWrites(false)
        await session.retryStorageCleanup()
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertNil(session.errorMessage)
        let deleted = await store.accessToken()
        XCTAssertNil(deleted)
    }

    func testUnauthorizedBusinessRequestWithoutBearerStillClearsSession() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse() }
        let store = FailingSessionTokenStore(token: makeToken())
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        await store.setFailReads(true)
        // 网络层的只读协议将读取失败映射成 nil，接着业务接口返回未鉴权。
        let requestToken = await store.accessToken()
        XCTAssertNil(requestToken)
        await session.handleUnauthorized(UnauthorizedRequest(authorization: nil, sessionIdentifier: session.sessionIdentifier))
        XCTAssertEqual(session.phase, .signedOut)
        await store.setFailReads(false)
        let deleted = try await store.readToken()
        XCTAssertNil(deleted)
    }

    func testLateAnonymous401FromPreviousSessionDoesNotClearNewLogin() async throws {
        let nextToken = makeToken()
        let data = try loginData(token: nextToken)
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("token-logout") == true {
                return MockHTTPResponse(statusCode: 204)
            }
            return MockHTTPResponse(chunks: [data])
        }
        let store = InMemoryTokenStore(token: makeToken())
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        // 旧请求没有读到 Bearer，但仍记录发出时的会话代次。
        let oldRequest = UnauthorizedRequest(authorization: nil, sessionIdentifier: session.sessionIdentifier)
        await session.logout()
        await session.login(username: "learner", password: UUID().uuidString)
        XCTAssertEqual(session.phase, .signedIn)
        XCTAssertNotEqual(oldRequest.sessionIdentifier, session.sessionIdentifier)
        await session.handleUnauthorized(oldRequest)
        XCTAssertEqual(session.phase, .signedIn)
        let saved = await store.accessToken()
        XCTAssertEqual(saved, nextToken)
    }

    func testReadFailureIsNotTreatedAsMissingToken() async throws {
        let harness = try NetworkTestHarness { _ in MockHTTPResponse() }
        let store = FailingSessionTokenStore()
        await store.setFailReads(true)
        let session = makeSession(store: store, harness: harness)
        await session.restore()
        XCTAssertEqual(session.phase, .storageFailure)
        XCTAssertEqual(session.errorMessage, "无法读取安全存储，请解锁设备后重试。")
        XCTAssertTrue(harness.requests.isEmpty)
    }

    func testLifecycleDrivesOfflineCacheBindRestoreAndReset() async throws {
        let suiteName = "AuthSessionTests.Offline.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuthSessionOffline-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let token = makeToken()
        let loginResponse = try loginData(token: token)
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("token-logout") == true {
                return MockHTTPResponse(statusCode: 204)
            }
            return MockHTTPResponse(chunks: [loginResponse])
        }

        let origin = "https://auth-offline.example.invalid"
        let tokenStore = InMemoryTokenStore()
        let context = SessionContext()
        let client = APIClient(
            tokenStore: tokenStore,
            session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(),
            sessionContext: context
        )
        let offlineCache = OfflineCacheStore(defaults: defaults, origin: origin, rootDirectory: root)
        let session = AuthSession(
            tokenStore: tokenStore,
            service: AuthService(client: client),
            sessionContext: context,
            readingPreferences: TTSReadingPreferences(defaults: defaults, origin: origin),
            lessonHistory: LessonHistoryStore(defaults: defaults, origin: origin),
            offlineCache: offlineCache
        )

        // 1. 启动无 token：离线缓存保持未绑定。
        await session.restore()
        XCTAssertEqual(session.phase, .signedOut)
        XCTAssertFalse(session.offlineCache.isBound)

        // 2. 登录成功：同步激活账号级离线空间，且重启后可凭同一 token 恢复绑定。
        await session.login(username: "learner", password: UUID().uuidString)
        XCTAssertEqual(session.phase, .signedIn)
        XCTAssertTrue(session.offlineCache.isBound)
        let boundDirectory = try XCTUnwrap(session.offlineCache.currentAccountDirectoryURL())

        let restartedOffline = OfflineCacheStore(defaults: defaults, origin: origin, rootDirectory: root)
        let restartedSession = AuthSession(
            tokenStore: tokenStore,
            service: AuthService(client: client),
            sessionContext: SessionContext(),
            readingPreferences: TTSReadingPreferences(defaults: defaults, origin: origin),
            lessonHistory: LessonHistoryStore(defaults: defaults, origin: origin),
            offlineCache: restartedOffline
        )
        await restartedSession.restore()
        XCTAssertEqual(restartedSession.phase, .signedIn)
        XCTAssertTrue(restartedSession.offlineCache.isBound)
        XCTAssertEqual(restartedSession.offlineCache.currentAccountDirectoryURL(), boundDirectory)

        // 3. 401 过期或主动登出均立即解绑离线缓存，阻止旧账号数据暴露给下一账号。
        await restartedSession.handleUnauthorized(
            UnauthorizedRequest(authorization: "Bearer \(token)", sessionIdentifier: restartedSession.sessionIdentifier)
        )
        XCTAssertEqual(restartedSession.phase, .signedOut)
        XCTAssertFalse(restartedSession.offlineCache.isBound)
        XCTAssertFalse(restartedSession.offlineReviewQueue.isBound)
        XCTAssertEqual(restartedSession.offlineReviewQueue.pendingCount, 0)
    }

    func testLifecyclePreservesPendingReviewsAcross401AndIsolatesAcrossAccounts() async throws {
        let suiteName = "AuthSessionTests.OfflineReviews.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AuthSessionOfflineReviews-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }

        let tokenA = makeToken()
        let tokenB = makeToken()
        let tokenA2 = makeToken()
        var loginSequence = [try loginData(token: tokenA), try loginData(token: tokenB), try loginData(token: tokenA2)]
        let harness = try NetworkTestHarness { request in
            if request.url?.path.hasSuffix("token-logout") == true {
                return MockHTTPResponse(statusCode: 204)
            }
            return MockHTTPResponse(chunks: [loginSequence.removeFirst()])
        }

        let origin = "https://auth-offline-reviews.example.invalid"
        let tokenStore = InMemoryTokenStore()
        let context = SessionContext()
        let client = APIClient(
            tokenStore: tokenStore,
            session: harness.session,
            baseURL: harness.baseURL.deletingLastPathComponent().deletingLastPathComponent(),
            notificationCenter: NotificationCenter(),
            sessionContext: context
        )
        let offlineCache = OfflineCacheStore(defaults: defaults, origin: origin, rootDirectory: root)
        let session = AuthSession(
            tokenStore: tokenStore,
            service: AuthService(client: client),
            sessionContext: context,
            readingPreferences: TTSReadingPreferences(defaults: defaults, origin: origin),
            lessonHistory: LessonHistoryStore(defaults: defaults, origin: origin),
            offlineCache: offlineCache
        )

        await session.restore()
        await session.login(username: "alice", password: UUID().uuidString)
        let frozenKey = UUID()
        _ = try await session.offlineReviewQueue.enqueueFlashcard(
            wordId: "901",
            wordText: "persist",
            expectedVersion: 4,
            rating: .good,
            idempotencyKey: frozenKey
        )
        XCTAssertEqual(session.offlineReviewQueue.pendingCount, 1)

        // 401 登出后内存立即清空，但磁盘原账号待同步队列必须保留。
        await session.handleUnauthorized(
            UnauthorizedRequest(authorization: "Bearer \(tokenA)", sessionIdentifier: session.sessionIdentifier)
        )
        XCTAssertEqual(session.offlineReviewQueue.pendingCount, 0)
        XCTAssertFalse(session.offlineReviewQueue.isBound)

        // 登录账号 bob：绝对不能看到 alice 的待同步评分。
        await session.login(username: "bob", password: UUID().uuidString)
        await session.offlineReviewQueue.loadFromDisk()
        XCTAssertEqual(session.offlineReviewQueue.pendingCount, 0)

        // 退出 bob 并重新登录 alice：自动恢复原待同步评分与原 Idempotency-Key。
        await session.logout()
        await session.login(username: "alice", password: UUID().uuidString)
        await session.offlineReviewQueue.loadFromDisk()
        XCTAssertEqual(session.offlineReviewQueue.pendingCount, 1)
        XCTAssertEqual(session.offlineReviewQueue.items.first?.idempotencyKey, frozenKey)
    }
}

/// 仅模拟安全存储的系统失败，登录网络仍通过 URLProtocol 测试完整编码、HTTP 与解码链路。
private actor FailingSessionTokenStore: SessionTokenStore {
    private var token: String?
    private var failWrites = false
    private var failReads = false

    init(token: String? = nil) { self.token = token }
    func setFailWrites(_ value: Bool) { failWrites = value }
    func setFailReads(_ value: Bool) { failReads = value }

    func readToken() throws -> String? {
        if failReads { throw CocoaError(.fileReadNoPermission) }
        return token
    }

    func setToken(_ value: String?) throws {
        if failWrites { throw CocoaError(.fileWriteNoPermission) }
        token = value
    }
}

import Foundation
import Security
import XCTest
@testable import EnglishLearning

/// 这些测试读写模拟器的真实 Keychain；随机 service 隔离每个用例，tearDown 清除全部测试条目。
final class KeychainTokenStoreTests: XCTestCase {
    private var service = ""
    private let account = "test-access-token"

    override func setUp() {
        super.setUp()
        service = "com.englishlearning.tests.\(UUID().uuidString)"
    }

    override func tearDown() {
        let status = SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ] as CFDictionary)
        XCTAssertTrue(status == errSecSuccess || status == errSecItemNotFound)
        super.tearDown()
    }

    func testSaveReloadUpdateAndDeleteAcrossInstances() async throws {
        let store = KeychainTokenStore(service: service, account: account)
        let absent = try await store.readToken()
        XCTAssertNil(absent)
        let first = UUID().uuidString
        try await store.setToken(first)

        // 新建对象仍能读到同一条目，验证凭据不是仅保存在实例内存里。
        let reloaded = KeychainTokenStore(service: service, account: account)
        let persisted = try await reloaded.readToken()
        XCTAssertEqual(persisted, first)
        let second = UUID().uuidString
        try await reloaded.setToken(second)
        let updated = await store.accessToken()
        XCTAssertEqual(updated, second)
        try await store.setToken(nil)
        try await store.setToken(nil)
        let deleted = try await reloaded.readToken()
        XCTAssertNil(deleted)
    }

    func testAccessibilityIsAfterFirstUnlockIncludingAfterUpdate() async throws {
        let store = KeychainTokenStore(service: service, account: account)
        try await store.setToken(UUID().uuidString)
        try await store.setToken(UUID().uuidString)
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ] as CFDictionary, &result)
        XCTAssertEqual(status, errSecSuccess)
        let attributes = try XCTUnwrap(result as? [String: Any])
        XCTAssertEqual(attributes[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlock as String)
    }

    func testDeletingOneAccountDoesNotDeleteAnother() async throws {
        let first = KeychainTokenStore(service: service, account: account)
        let other = KeychainTokenStore(service: service, account: "other-account")
        let token = UUID().uuidString
        try await first.setToken(UUID().uuidString)
        try await other.setToken(token)
        try await first.setToken(nil)
        let remaining = try await other.readToken()
        XCTAssertEqual(remaining, token)
    }

    func testInvalidTokenDoesNotReplaceExistingValue() async throws {
        let store = KeychainTokenStore(service: service, account: account)
        let token = UUID().uuidString
        try await store.setToken(token)
        for invalid in ["", "   ", "\r", "\n"] {
            do {
                try await store.setToken(invalid)
                XCTFail("无效凭据必须被拒绝")
            } catch let error as KeychainError {
                XCTAssertEqual(error.status, errSecParam)
            }
        }
        let remaining = try await store.readToken()
        XCTAssertEqual(remaining, token)
    }

    func testCorruptedDataThrowsInsteadOfPretendingSignedOut() async throws {
        // 手工写入无法解码的字节，模拟旧版本或损坏的条目；错误必须保留到会话层。
        let status = SecItemAdd([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecValueData as String: Data([0xFF])
        ] as CFDictionary, nil)
        XCTAssertEqual(status, errSecSuccess)
        let store = KeychainTokenStore(service: service, account: account)
        do {
            _ = try await store.readToken()
            XCTFail("损坏的条目不能被当作没有 token")
        } catch let error as KeychainError {
            XCTAssertEqual(error.status, errSecDecode)
        }
        let requestToken = await store.accessToken()
        XCTAssertNil(requestToken)
    }
}

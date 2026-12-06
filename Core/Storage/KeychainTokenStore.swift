import Foundation
import Security

/// actor 将同一个存储实例的读写串行执行；密码永不落盘，只有服务器返回的 token 存入 Keychain。
/// service + account 唯一定位当前 App 的凭据，不启用跨 App 共享或 iCloud 同步。
actor KeychainTokenStore: SessionTokenStore {
    private let service: String
    private let account: String

    init(service: String = "com.englishlearning.app.auth", account: String = "access-token") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    func readToken() throws -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        // 首次安装或登出后没有条目是正常情况；其他系统错误必须交给会话层展示。
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            throw KeychainError(status: errSecDecode)
        }
        return token
    }

    func setToken(_ token: String?) throws {
        guard let token = token else {
            let status = SecItemDelete(query as CFDictionary)
            // 重复登出也是成功，不把“条目已经不存在”当作删除失败。
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw KeychainError(status: status)
            }
            return
        }
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !token.contains("\r"), !token.contains("\n") else {
            throw KeychainError(status: errSecParam)
        }
        let values: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            // 设备重启后首次解锁才能读，此后锁屏期间仍可供后台请求使用。
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        // 优先更新已有条目，避免“先删除再写入”在写入失败时丢掉原凭据。
        let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            values.forEach { attributes[$0.key] = $0.value }
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError(status: addStatus) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }
}

/// 只携带系统状态码，不把 token 或密码拼进报错、日志或界面文案。
struct KeychainError: LocalizedError {
    let status: OSStatus

    var errorDescription: String? {
        "无法访问安全存储（\(status)），请重试。"
    }
}

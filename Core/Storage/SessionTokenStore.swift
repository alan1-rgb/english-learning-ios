import Foundation

/// 会话层需要读、写和删除凭据；网络层仍只依赖 TokenStore 的只读接口。
/// 与 accessToken() 不同，readToken() 会抛出存储错误，避免启动时把 Keychain 故障当作未登录。
protocol SessionTokenStore: TokenStore {
    func readToken() async throws -> String?
    func setToken(_ token: String?) async throws
}

extension SessionTokenStore {
    /// 请求构造无法抛出存储错误时按无凭据处理；启动和持久化操作使用上面的可抛错接口。
    func accessToken() async -> String? {
        try? await readToken()
    }
}

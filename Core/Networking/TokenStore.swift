import Foundation

/// 请求只依赖这个读取接口，不关心 token 将来存放在 Keychain、内存还是其他位置。
/// 异步接口允许后续实现使用 actor；Sendable 表示它可以安全地供不同任务共享。
protocol TokenStore: Sendable {
    func accessToken() async -> String?
}

/// 仅供工程占位和测试使用：进程退出后 token 即丢失，不会写入磁盘。
/// actor 会串行保护内部状态，避免登录更新 token 与网络请求读取 token 时发生数据竞争。
actor InMemoryTokenStore: SessionTokenStore {
    private var token: String?

    init(token: String? = nil) {
        self.token = token
    }

    func accessToken() async -> String? {
        token
    }

    /// 测试和预览使用同一套可写协议；正式 App 只创建 KeychainTokenStore。
    func readToken() async throws -> String? {
        token
    }

    /// 传入 nil 表示清除登录状态；这里不负责登录、刷新 token 或持久化。
    func setToken(_ token: String?) {
        self.token = token
    }
}

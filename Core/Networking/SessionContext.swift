import Foundation

/// 用随机代次标识一次本地会话，不包含任何凭据，也不会作为 HTTP 请求头发送给服务器。
/// 即使 Keychain 暂时不可读，请求仍可记录所属会话，避免迟到的无 Bearer 401 清掉新登录。
final class SessionContext: @unchecked Sendable {
    static let shared = SessionContext()
    private let lock = NSLock()
    private var generation = UUID()

    var identifier: UUID {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// 登录、启动恢复和退出时切换代次；锁保护同步读取，网络任务与主线程可以安全共享。
    func advance() {
        lock.lock()
        defer { lock.unlock() }
        generation = UUID()
    }
}

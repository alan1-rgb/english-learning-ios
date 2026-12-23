import Foundation
import Combine

/// 所有界面状态都在主线程更新；页面只观察状态，不直接操作 Keychain 或拼装网络请求。
@MainActor
final class AuthSession: ObservableObject {
    enum Phase: Equatable {
        case restoring
        case signedOut
        case signedIn
        case storageFailure
    }

    @Published private(set) var phase: Phase = .restoring
    @Published private(set) var isSubmitting = false
    @Published private(set) var isSigningOut = false
    @Published private(set) var errorMessage: String?

    private let tokenStore: any SessionTokenStore
    private let service: AuthService
    private var activeToken: String?
    private var hasRestored = false
    private let sessionContext: SessionContext
    // 账号级朗读偏好由会话切换驱动；视图退出后不会把上一账号的设置带入下一账号。
    let readingPreferences: TTSReadingPreferences
    // 首页、目录和正文共用此对象；会话切换同步清空内存中的上一账号历史。
    let lessonHistory: LessonHistoryStore
    // 账号级离线缓存仓库：与课文历史沿用相同的 origin + username SHA-256 隔离与生命周期同步。
    let offlineCache: OfflineCacheStore
    // O3 账号级待同步闪卡评分队列：严格绑定并复用同一个 offlineCache 的账号目录与代次。
    let offlineReviewQueue: OfflineReviewQueueStore

    /// 测试可注入独立代次对象；生产客户端与会话默认共享同一个上下文。
    init(tokenStore: any SessionTokenStore, service: AuthService, sessionContext: SessionContext = .shared,
         readingPreferences: TTSReadingPreferences? = nil, lessonHistory: LessonHistoryStore? = nil,
         offlineCache: OfflineCacheStore? = nil, offlineReviewQueue: OfflineReviewQueueStore? = nil) {
        self.tokenStore = tokenStore
        self.service = service
        self.sessionContext = sessionContext
        self.readingPreferences = readingPreferences ?? TTSReadingPreferences()
        self.lessonHistory = lessonHistory ?? LessonHistoryStore()
        let resolvedOfflineCache = offlineCache ?? OfflineCacheStore()
        self.offlineCache = resolvedOfflineCache
        self.offlineReviewQueue = offlineReviewQueue ?? OfflineReviewQueueStore(offlineCache: resolvedOfflineCache)
    }

    var sessionIdentifier: UUID { sessionContext.identifier }

    /// 启动只读取本地凭据，不额外请求用户资料；实际过期状态由后续请求的 401 告知。
    func restore() async {
        guard !hasRestored else { return }
        hasRestored = true
        do {
            let token = try await tokenStore.readToken()
            guard let token = token, !token.isEmpty else {
                readingPreferences.reset()
                lessonHistory.reset()
                offlineCache.reset()
                offlineReviewQueue.reset()
                phase = .signedOut
                return
            }
            sessionContext.advance()
            activeToken = token
            readingPreferences.restore(token: token)
            lessonHistory.restore(token: token)
            offlineCache.restore(token: token)
            offlineReviewQueue.syncAccountBinding()
            phase = .signedIn
        } catch {
            errorMessage = "无法读取安全存储，请解锁设备后重试。"
            phase = .storageFailure
        }
    }

    func login(username: String, password: String) async {
        // UI 禁用按钮之外再加一道状态检查，键盘提交和快速点击也不会重复发送请求。
        guard phase == .signedOut, !isSubmitting else { return }
        let username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !password.isEmpty else {
            errorMessage = "请输入用户名和密码"
            return
        }
        isSubmitting = true
        errorMessage = nil
        defer { isSubmitting = false }
        do {
            // 密码不裁剪，避免改变用户的真实密码；它只作为这一次调用的参数存在。
            let token = try await service.login(username: username, password: password)
            try Task.checkCancellation()
            do {
                try await tokenStore.setToken(token)
            } catch {
                errorMessage = "无法保存登录信息，请重试。"
                return
            }
            // 持久化成功后才发布已登录状态，避免 UI 成功而重启后又丢失会话。
            sessionContext.advance()
            activeToken = token
            readingPreferences.activate(username: username, token: token)
            lessonHistory.activate(username: username, token: token)
            offlineCache.activate(username: username, token: token)
            offlineReviewQueue.syncAccountBinding()
            phase = .signedIn
        } catch is CancellationError {
            // 页面任务被取消不属于登录失败，不向用户显示网络错误。
        } catch APIError.http(let status, _, _) where status == 401 {
            errorMessage = "用户名或密码不正确"
        } catch {
            // 不直接展示服务端正文，避免未经处理的内部报错或敏感字段出现在登录页。
            errorMessage = "登录失败，请检查网络后重试。"
        }
    }

    func logout() async {
        guard phase == .signedIn, !isSigningOut else { return }
        isSigningOut = true
        defer { isSigningOut = false }
        var message: String?
        do {
            // 请求构造时仍可读取当前 token，让服务器有机会撤销这次登录。
            try await service.logout()
        } catch {
            message = "已退出此设备；服务器会话注销未确认。"
        }
        // 网络错误和取消都不能跳过本地清理，离线时用户也能退出此设备。
        await clearLocalSession(message: message)
    }

    func handleUnauthorized(_ request: UnauthorizedRequest) async {
        guard phase == .signedIn, !isSigningOut,
              request.sessionIdentifier == sessionContext.identifier,
              let token = activeToken else { return }
        // 有 Bearer 时核对请求身份，忽略旧凭据的迟到响应。
        // 若业务请求因安全存储暂不可读而没有 Bearer，401 仍须清理当前会话；登录表单的 401 除外。
        let matchesCurrentToken = request.authorization == "Bearer \(token)"
        let missingBusinessCredential = request.authorization == nil && !request.isLoginRequest
        guard matchesCurrentToken || missingBusinessCredential else { return }
        // 在任何 await 前锁住退出流程；多个并发 401 只触发一次清理。
        isSigningOut = true
        defer { isSigningOut = false }
        await clearLocalSession(message: "登录已过期，请重新登录。")
    }

    /// 删除失败时提供明确的恢复入口；完成清理前不允许重新登录覆盖未清理的凭据。
    func retryStorageCleanup() async {
        guard phase == .storageFailure, !isSigningOut else { return }
        isSigningOut = true
        defer { isSigningOut = false }
        await clearLocalSession(message: nil)
    }

    private func clearLocalSession(message: String?) async {
        // 先让所有在途请求失去当前身份，再等待 Keychain 删除，防止旧通知影响下一次登录。
        sessionContext.advance()
        activeToken = nil
        readingPreferences.reset()
        lessonHistory.reset()
        offlineCache.reset()
        offlineReviewQueue.reset()
        do {
            try await tokenStore.setToken(nil)
            errorMessage = message
            phase = .signedOut
        } catch {
            errorMessage = "无法清除安全存储中的登录信息，请解锁设备后重试。"
            // 不继续展示主界面，也不假装已经删除成功；重启仍可能读到未删除的条目。
            phase = .storageFailure
        }
    }
}

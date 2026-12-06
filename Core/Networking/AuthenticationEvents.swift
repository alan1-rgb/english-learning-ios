import Foundation

extension Notification.Name {
    /// 网络层仅报告失效事实，页面跳转和 Keychain 清理由 App 层决定。
    static let apiUnauthorized = Notification.Name("EnglishLearning.apiUnauthorized")
}

/// 保存发生 401 的请求身份，以便忽略旧会话迟到的响应；此对象仅在进程内传递，不能打印或持久化。
struct UnauthorizedRequest {
    let authorization: String?
    let sessionIdentifier: UUID
    // 登录失败只应由表单显示；不让未携带凭据的登录请求影响稍后建立的新会话。
    var isLoginRequest = false
}

enum AuthenticationEvents {
    static func reportIfUnauthorized(
        _ response: URLResponse,
        request: URLRequest,
        sessionIdentifier: UUID,
        center: NotificationCenter
    ) {
        guard (response as? HTTPURLResponse)?.statusCode == 401 else { return }
        center.post(
            name: .apiUnauthorized,
            object: UnauthorizedRequest(
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                sessionIdentifier: sessionIdentifier,
                isLoginRequest: request.url?.path.hasSuffix("/auth/token-login") == true
            )
        )
    }
}

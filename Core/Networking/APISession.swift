import Foundation

/// 正式请求共用不落盘的 URLSession，避免登录响应中的 token 被系统 HTTP 缓存写入磁盘。
/// ephemeral 仍会复用连接；关闭 Cookie 和 URLCache 后，唯一持久化凭据的位置就是 Keychain。
enum APISession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()
}

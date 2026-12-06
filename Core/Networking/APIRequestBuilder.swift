import Foundation

/// 限定常见 HTTP 方法，避免调用处手写字符串时拼错。
enum HTTPMethod: String {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"
}

/// 两种客户端共用 URL、鉴权和超时设置；每次请求都重新读取 token，不缓存旧登录状态。
struct APIRequestBuilder {
    let baseURL: URL?
    let tokenStore: any TokenStore

    func makeRequest(
        path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem],
        body: Data? = nil,
        accept: String = "application/json",
        idempotencyKey: UUID? = nil
    ) async throws -> URLRequest {
        // path 只表示相对于 API 根路径的路径，查询参数必须走 queryItems 的百分号编码。
        // 禁止完整 URL 和上级目录，避免携带 Bearer token 的请求意外离开配置的 API 地址。
        guard let baseURL = baseURL,
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              ["https", "http"].contains(scheme),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              !path.contains("://"), !path.contains("?"), !path.contains("#"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw APIError.invalidRequest("API 地址或相对路径无效。")
        }

        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let endpoint = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.path = "/" + [basePath, endpoint].filter { !$0.isEmpty }.joined(separator: "/")
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else {
            throw APIError.invalidRequest("无法构造 API 请求地址。")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = method.rawValue
        // iOS 使用独立 Bearer 会话，不发送 URLSession 可能保存的 Web 登录 Cookie。
        request.httpShouldHandleCookies = false
        request.httpBody = body
        request.setValue(accept, forHTTPHeaderField: "Accept")
        // UUID 的字符和长度满足后端约束；重试时由业务层传回同一个值，服务器即可识别同一次评分。
        if let idempotencyKey = idempotencyKey {
            request.setValue(idempotencyKey.uuidString, forHTTPHeaderField: "Idempotency-Key")
        }
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token = await tokenStore.accessToken(), !token.isEmpty {
            // 拒绝换行符，防止把损坏的凭据当成额外 HTTP 请求头发送。
            guard !token.contains("\r"), !token.contains("\n") else {
                throw APIError.invalidRequest("访问凭据包含无效字符。")
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        try Task.checkCancellation()
        return request
    }
}

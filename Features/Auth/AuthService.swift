import Foundation

/// 只封装已部署的 Token 登录契约，不使用 Web 的 Cookie/CSRF 登录流程。
struct AuthService {
    let client: APIClient

    private struct LoginBody: Encodable {
        let username: String
        let password: String
    }

    private struct LoginResponse: Decodable {
        let token: String
        let tokenType: String
        let expiresAt: String
    }

    func login(username: String, password: String) async throws -> String {
        let response: LoginResponse = try await client.send(
            path: "api/v1/auth/token-login",
            method: .post,
            body: LoginBody(username: username, password: password)
        )
        // 后端发放 43 位 Base64URL 不透明令牌；拒绝空值或异常类型，避免存下无法使用的凭据。
        let alphabet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard response.token.count == 43,
              response.token.unicodeScalars.allSatisfy({ alphabet.contains($0) }),
              response.tokenType == "Bearer",
              !response.expiresAt.isEmpty else {
            throw APIError.invalidResponse
        }
        // 30 天有效期由服务端管理，不解码不透明令牌、不自动续期；过期后按 401 退出。
        return response.token
    }

    func logout() async throws {
        try await client.sendIgnoringResponse(path: "api/v1/auth/token-logout", method: .post)
    }
}

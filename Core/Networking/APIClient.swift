import Foundation

/// 只负责一次 HTTP 请求及 JSON 转换，不负责登录跳转、token 刷新或自动重试。
/// session 可注入 URLProtocol mock；生产默认地址始终来自 Config.apiBaseURL。
struct APIClient {
    private let session: URLSession
    private let requestBuilder: APIRequestBuilder

    init(
        tokenStore: any TokenStore,
        session: URLSession = .shared,
        baseURL: URL? = Config.apiBaseURL
    ) {
        self.session = session
        self.requestBuilder = APIRequestBuilder(baseURL: baseURL, tokenStore: tokenStore)
    }

    /// 无请求体的调用，常用于 GET；返回类型由调用方的 Decodable 模型决定。
    func send<Response: Decodable>(
        path: String,
        method: HTTPMethod = .get,
        queryItems: [URLQueryItem] = []
    ) async throws -> Response {
        try await perform(path: path, method: method, queryItems: queryItems, body: nil)
    }

    /// 带 JSON 请求体的调用；Swift 的 camelCase 属性编码为服务端常见的 snake_case。
    func send<Body: Encodable, Response: Decodable>(
        path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem] = [],
        body: Body
    ) async throws -> Response {
        let encodedBody: Data
        do {
            // 每次创建编码器，避免多个并发请求修改共享编码器的配置。
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encodedBody = try encoder.encode(body)
        } catch {
            throw APIError.encoding(error)
        }
        return try await perform(path: path, method: method, queryItems: queryItems, body: encodedBody)
    }

    private func perform<Response: Decodable>(
        path: String,
        method: HTTPMethod,
        queryItems: [URLQueryItem],
        body: Data?
    ) async throws -> Response {
        let request = try await requestBuilder.makeRequest(
            path: path, method: method, queryItems: queryItems, body: body
        )
        let data: Data
        let response: URLResponse
        do {
            // 只调用一次 data(for:)；包括 GET 在内，失败后由调用方决定是否重新请求。
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIResponseValidator.transportError(error)
        }
        try APIResponseValidator.validate(response, data: data)
        do {
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }
}

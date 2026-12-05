import Foundation

/// 保留错误所属阶段，调用方可以分别处理鉴权失败、服务端拒绝和连接异常。
/// HTTP 错误同时保留业务 code/message；没有 JSON 错误体时这两个值为 nil。
enum APIError: Error {
    case invalidRequest(String)
    case invalidResponse
    case http(statusCode: Int, code: String?, message: String?)
    case business(code: String?, message: String?)
    case network(Error)
    case encoding(Error)
    case decoding(Error)
}

extension APIError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidRequest(let reason):
            return reason
        case .invalidResponse:
            return "服务器未返回有效的 HTTP 响应。"
        case .http(let statusCode, _, let message):
            return message ?? "HTTP 请求失败（\(statusCode)）。"
        case .business(_, let message):
            return message ?? "服务器未能完成本次操作。"
        case .network(let error):
            return "网络请求失败：\(error.localizedDescription)"
        case .encoding(let error):
            return "请求编码失败：\(error.localizedDescription)"
        case .decoding(let error):
            return "响应解码失败：\(error.localizedDescription)"
        }
    }
}

/// 只读取错误约定用到的字段，不要求错误响应和成功模型拥有相同结构。
/// 数字 code 转成字符串后统一交给调用方；缺少或类型异常的字段不会掩盖 HTTP 状态。
private struct APIErrorPayload: Decodable {
    let success: Bool?
    let code: String?
    let message: String?

    private enum CodingKeys: String, CodingKey {
        case success, code, message
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        success = try? values.decode(Bool.self, forKey: .success)
        message = try? values.decode(String.self, forKey: .message)
        if let text = try? values.decode(String.self, forKey: .code) {
            code = text
        } else if let number = try? values.decode(Int.self, forKey: .code) {
            code = String(number)
        } else {
            code = nil
        }
    }
}

/// 普通 JSON 请求和 SSE 握手共用状态码校验，确保 401/500 不被误报为解码错误。
enum APIResponseValidator {
    static func validate(_ response: URLResponse, data: Data) throws {
        guard let response = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        let payload = try? JSONDecoder().decode(APIErrorPayload.self, from: data)
        guard (200..<300).contains(response.statusCode) else {
            throw APIError.http(
                statusCode: response.statusCode,
                code: payload?.code,
                message: payload?.message
            )
        }
        // 仅把显式 success:false 当作业务失败，不猜测 0、200 等 code 的成功含义。
        // 在正式后端协议确定前，普通 JSON 对象和数组仍可直接解码。
        if payload?.success == false {
            throw APIError.business(code: payload?.code, message: payload?.message)
        }
    }

    /// 不重复包装已有 APIError；任务取消保留 CancellationError，方便调用方结束任务。
    static func transportError(_ error: Error) -> Error {
        if error is CancellationError || Task.isCancelled {
            return CancellationError()
        }
        return (error as? APIError) ?? APIError.network(error)
    }
}

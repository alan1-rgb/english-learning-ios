import Foundation

/// 能力检查的错误只展示固定分类、状态码与已知字段名，不能把服务端正文或请求地址带进提示。
/// 这样用户能分辨网络超时、登录失效和协议不兼容，也不会意外显示 token 或提供商密钥。
enum ChatCapabilityDiagnostic {
    static func message(for error: Error) -> String {
        let reason: String
        switch error {
        case is CancellationError:
            reason = "检查已取消，请重新检查"
        case APIError.http(let status, _, _):
            reason = status == 401 ? "登录已失效（HTTP 401），请重新登录" : "能力接口请求失败（HTTP \(status)）"
        case APIError.decoding(let underlying):
            reason = decodingReason(underlying)
        case APIError.network(let underlying):
            let code = (underlying as NSError).code
            reason = code == NSURLErrorTimedOut
                ? "能力接口请求超时（URLError \(code)），请稍后重试或检查后端响应耗时"
                : "无法连接能力接口（网络错误 \(code)），请检查网络后重试"
        case APIError.invalidResponse:
            reason = "能力接口未返回有效 HTTP 响应"
        case APIError.business:
            reason = "能力接口拒绝了本次检查"
        default:
            reason = "能力检查未完成，请重试"
        }
        return "AI 聊天服务检查失败：\(reason)。"
    }

    private static func decodingReason(_ error: Error) -> String {
        // 不采用 debugDescription，因为它可能包含响应原文；字段名仅允许本地 DTO 定义的白名单。
        let fields: Set<String> = ["configured", "transcriptionAvailable", "visionAvailable", "visionPending", "contextRounds", "maxTextLength"]
        let field: String?
        let detail: String
        switch error {
        case DecodingError.keyNotFound(let key, _):
            field = key.stringValue
            detail = "缺少字段"
        case DecodingError.typeMismatch(_, let context):
            field = context.codingPath.last?.stringValue
            detail = "字段类型错误"
        case DecodingError.valueNotFound(_, let context):
            field = context.codingPath.last?.stringValue
            detail = "必填字段为空"
        default:
            field = nil
            detail = "响应不是有效的能力 JSON"
        }
        let name = field.flatMap { fields.contains($0) ? $0 : nil }
        return "能力响应解码失败（\(detail)\(name.map { "：\($0)" } ?? "")）"
    }
}

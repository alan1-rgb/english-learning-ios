import Foundation

/// 集中保留环境配置入口。正式接入 API 时从这里配置地址，避免把域名散落在页面里。
enum Config {
    // .invalid 是保留的无效域名后缀，明确表示当前尚未配置服务端。
    // 这里保留可选 URL，避免用强制解包；此阶段不会读取它来发起网络请求。
    static let apiBaseURL: URL? = URL(string: "https://api.example.invalid")
}

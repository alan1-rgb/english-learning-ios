import Foundation

/// 集中保留环境配置入口。正式接入 API 时从这里配置地址，避免把域名散落在页面里。
enum Config {
    // .invalid 是保留的无效域名后缀，明确表示当前尚未配置服务端。
    // 保留可选 URL，避免强制解包；网络客户端默认读取它，地址无效时返回请求错误。
    // 当前页面未接入网络层，因此启动 App 不会自动请求这个占位地址。
    static let apiBaseURL: URL? = URL(string: "https://api.example.invalid")
}

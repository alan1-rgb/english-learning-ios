import Foundation

/// 集中配置服务端 origin（不含 /api/v1），具体接口路径由各业务服务声明。
enum Config {
    // 默认值来自已部署的 Token 登录环境；域名不是密钥，生产切换时只需修改此处。
    // 启动恢复只读取 Keychain，用户提交登录或调用业务接口时才会向服务器发起请求。
    static let apiBaseURL: URL? = URL(string: "https://8080-agq2et255d5pwluuxx7enyot6e.instabox.tech")
}

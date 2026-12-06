# 网络层

仅依赖 Foundation，支持 iOS 16+。网络客户端独立于 SwiftUI；登录页已接入网络层，启动恢复只读取 Keychain，不发起请求。

## 配置与凭据

- 默认 API 根地址来自 `Core/Config.swift` 的 `Config.apiBaseURL`，默认使用已部署的 `https://8080-agq2et255d5pwluuxx7enyot6e.instabox.tech`，不含 `/api/v1`；业务调用使用 `api/v1/...` 相对路径。
- `APIClient` 和 `SSEClient` 都要求注入 `TokenStore`，并支持注入 `URLSession` 和测试用 `baseURL`。
- `TokenStore.accessToken()` 是异步读取接口。`InMemoryTokenStore` 使用 actor 保护状态，仅在内存保存凭据；`setToken(nil)` 清除凭据。正式 App 使用 `Core/Storage/KeychainTokenStore`，登录状态由 `Features/Auth/AuthSession` 管理，不自动刷新。
- 每次请求重新读取 token；非空值放入 `Authorization: Bearer <运行时凭据>`。不把 token 写入 URL、普通文件或日志；唯一持久化位置为 Keychain。默认 `APISession.shared` 使用 ephemeral 配置，禁用 URLCache 和 Cookie。
- `path` 是相对于 API 根路径的路径，保留根地址的路径前缀。查询参数通过 `[URLQueryItem]` 传入，不要在 path 中拼接 `?` 或完整 URL。根地址不接受查询、fragment 或用户密码。
- 每个请求的 `timeoutInterval` 为 30 秒，忽略本地 URL 缓存。流式响应使用 URLSession 的等待数据超时语义，这不是整段 SSE 会话必须在 30 秒内结束的总时限。

## JSON 请求

```swift
import Foundation

// 模型字段使用 camelCase；user_id 经 convertFromSnakeCase 变为 userId。
struct Profile: Decodable {
    let userId: Int
    let displayName: String
}

let tokenStore = KeychainTokenStore()
let client = APIClient(tokenStore: tokenStore)

// 在调用方的异步上下文内执行。登录流程可先把运行时获得的凭据交给 tokenStore。
let profile: Profile = try await client.send(path: "api/v1/me")

struct UpdateProfile: Encodable {
    let displayName: String
}
let updated: Profile = try await client.send(
    path: "api/v1/me",
    method: .patch,
    body: UpdateProfile(displayName: "学习者")
)
```

请求体通过 `JSONEncoder.convertToSnakeCase` 编码，成功响应通过 `JSONDecoder.convertFromSnakeCase` 解码，每次请求使用独立编解码器。响应直接解码为调用方提供的模型，不自动拆解 `data` 包装。`sendIgnoringResponse(path:method:)` 用于登出等 204/空响应体场景，仍执行 HTTP 和业务错误检查。普通 `send` 方法需要有效 JSON，收到空响应体会返回解码错误。内部使用 `bytes(for:)` 在响应头到达时检查 401，再收集响应体解码，不影响调用处的普通 JSON API。

错误分类：

| APIError | 含义 |
| --- | --- |
| `invalidRequest` | 根地址、路径或凭据格式无效，请求不会发出 |
| `invalidResponse` | 非 HTTP 响应，或 SSE 响应的媒体类型不正确 |
| `http(statusCode:code:message:)` | 非 2xx；始终保留状态码，尽力读取顶层 code/message |
| `business(code:message:)` | 2xx JSON 顶层明确返回 `success: false` |
| `network` | URLSession 失败，保留原始 Error，包括 URLError |
| `encoding` / `decoding` | 请求 JSON 编码失败 / 成功响应解码失败，保留原始 Error |

当前错误体约定为顶层 `{ "code": "…", "message": "…" }`；整数 code 转成字符串。缺失字段、非 JSON 错误页不会掩盖 HTTP 状态。Token 登录已按部署契约接入；通用接口仍仅用显式 `success: false` 判断 2xx 业务失败，不猜测 `code == 0` 或 `code == 200` 的含义，不自动识别嵌套 error 结构。后续业务接口按实际协议扩展共享的 `APIResponseValidator`。

JSON/SSE 收到 401 响应头即发布 `.apiUnauthorized`，包括空/非 JSON/中断的错误响应。App 监听后负责清理和路由，网络层不直接依赖 UI。通知携带进程内的 Authorization 和 `SessionContext` 代次，以区分旧会话；这些值不可记录日志。测试应注入独立 NotificationCenter/SessionContext，避免交叉影响。

任务取消保留 `CancellationError`。所有方法均只提交一次 URLSession 请求，GET 失败也不自动重试，401 不自动刷新或重发。

## SSE

`SSEClient.stream` 返回 `AsyncStream<Result<SSEEvent, APIError>>`。每个成功元素包含 `event` 和原始文本 `data`；失败元素最多一个，随后结束流。

```swift
let sse = SSEClient(tokenStore: tokenStore)
// lastSeq 是调用方维护的字符串游标；nil 不额外添加参数，非 nil 覆盖同名查询项。
let connection = sse.connection(path: "api/v1/events", lastSeq: nil)
let consumer = Task {
    // 解析异常、提前返回及 EOF 都显式关闭生产者，不依赖消费者是否正在等待 next()。
    defer { connection.cancel() }
    for await result in connection.events {
        switch result {
        case .success(let event):
            // 业务层在这里处理 event.event / event.data，并按实际协议更新游标。
            // 如 data 是 JSON，可由调用方按自己的模型继续解码。
            _ = event
        case .failure(let error):
            // 调用方决定是否提示、何时重连，以及下一次使用哪个 lastSeq。
            _ = error
        }
    }
}

// 所属功能结束时同时关闭网络与消费任务；即使消费端正在 await 其他 GET，也会立即停止 SSE。
connection.cancel()
consumer.cancel()
```

行为约定：

- GET 请求带 `Accept: text/event-stream` 和相同的 Bearer/30 秒超时设置；成功响应必须为 `text/event-stream`（允许 charset 参数）。
- 使用 `URLSession.bytes(for:)` 增量读取。按字节拼出完整行后才解码 UTF-8，兼容跨网络块的字段、中文字符、LF、CRLF、CR 和开头的 BOM。
- 空行结束一个事件；多条 `data` 以换行连接；缺少或空 `event` 时使用 `message`。`data:` 可输出空字符串，只有 event 没有 data 的块不输出。
- 忽略注释/心跳、未知字段、`id` 和 `retry`，不从数据内容推测续传游标。显式 `lastSeq` 原样作为查询值交给 URLComponents 编码。
- 正常 EOF 直接结束；缺少结束空行的尾部事件丢弃；异常断线输出 failure 后结束。服务端 `retry` 字段不会触发重连。
- 非 2xx 最多读取 64 KiB 错误体，随后返回 HTTP 错误；错误体过大、损坏或读取中断时仍保留已知状态码。
- `SSEClient.connection` 返回 `events` 与可重复调用的 `cancel`，用于明确管理长连接。取消正在等待 next() 的消费 Task 也会通过 onTermination 取消生产任务；消费端可能在等待其他工作时，应直接调用连接的 cancel。仅 `break` 循环不能代替显式关闭；取消只影响对应请求，不会使注入的整个 session 失效。
- 使用无界 AsyncStream 缓冲以避免静默丢失事件；调用方应持续消费并管理任务生命周期。当前不实现事件落盘或背压。

## 测试与验证边界

`Tests/MockURLProtocol.swift` 为每个测试注册独立域名，使用 ephemeral URLSession，拦截全部请求并禁止真实网络访问。注册表和请求记录用锁保护，可避免测试并行时互相覆盖。

- `APIClientTests`：成功 snake_case 解码、JSON 编码、鉴权、token 更新/清除、路径前缀、查询转义、30 秒超时、401、500（数字 code）、非 JSON 错误体、网络错误、编解码错误、显式业务错误、无效根地址，以及失败请求不重试。
- `SSEClientTests`：多事件、多行 data、默认事件类型、续传参数覆盖与转义、每字节分片（含中文和 CRLF）、BOM、CR、空 data、空格与 Unicode 组合字符保留、半行和未结束事件、401/500、异常断线、Content-Type 校验、取消消费关闭连接。
- `AuthenticationEventsTests`：JSON/SSE 401 通知、未结束/中断错误体、非 401 不通知、204 空响应和禁用持久缓存配置。
- `AuthSessionTests` 与 `KeychainTokenStoreTests`：登录状态、启动恢复、登出、旧会话通知隔离，以及 Keychain 真实存取，详见根目录与 Storage README。
- 状态机额外断言结束空行到达前不派发事件，避免 URLSession 合并数据块掩盖提前派发问题。

测试使用 XCTest 的异步 expectation 等待，需要 Xcode 14.3+。工程生成和运行方法见根目录 README。当前 Linux 没有 Swift、Xcode 或 XcodeGen，尚未编译 Swift 或运行 XCTest；静态检查不能替代后续 macOS CI 验证。

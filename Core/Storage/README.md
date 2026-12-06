# 会话存储

`KeychainTokenStore` 实现 `SessionTokenStore`（扩展只读 `TokenStore`），是正式 App 使用的唯一 token 持久化实现，无第三方依赖。

- 使用 `Security` 框架的 generic password 条目；默认 service 为 `com.englishlearning.app.auth`，account 为 `access-token`。
- `kSecAttrAccessibleAfterFirstUnlock`：设备重启后首次解锁才可读，此后锁屏时仍可读取。不启用 Keychain Sharing 或 iCloud 同步。
- actor 串行保护同一实例的读写；更新优先 `SecItemUpdate`，条目不存在时 `SecItemAdd`，不先删除旧值。
- `readToken()` 抛出系统错误，仅 `errSecItemNotFound` 表示未登录。协议兼容用的 `accessToken()` 在读取失败时返回 nil，启动恢复使用可抛错的接口。
- `setToken(nil)` 删除条目，重复删除也成功。保存或删除失败保留错误，由会话层明确显示，不能伪装成持久化成功。
- 密码仅用于登录请求，不保存到 Keychain、UserDefaults 或日志；生产 HTTP session 使用 ephemeral 配置且禁用 URLCache，避免 token 响应经缓存落盘。
- Keychain 可能跨 App 卸载保留，这是系统行为；本次不添加卸载后重置标记。

`InMemoryTokenStore` 仅用于测试和预览。Keychain 测试使用随机 service 隔离，`tearDown` 删除测试条目，覆盖跨实例读取、更新、删除幂等、可访问级别、账户隔离和损坏数据。

本机为 Linux，缺少 Security/iOS SDK、Swift、Xcode 与 XcodeGen。上述 Keychain XCTest 尚未执行，须由 macOS + Xcode 的后续验证确认；静态检查无法证明 Keychain 在模拟器或真机上的行为。

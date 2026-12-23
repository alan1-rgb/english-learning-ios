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

## 离线缓存基础（O1：`OfflineCacheStore` + `OfflineCacheManifest`）

- 磁盘根目录固定为 `Application Support/OfflineCache/v1/<originDigest>/<accountDigest>/`，并在创建时设置 `URLResourceValues.isExcludedFromBackup = true`（不放入易被系统随机局部驱逐的 `Library/Caches`，也不进入 iCloud 备份）。
- 账号隔离严格沿用 `LessonHistoryStore`：`SHA256(origin)` 与 `SHA256(trimmedUsername)` 构成物理分账号目录，路径中绝不出现明文用户名、API origin 或 token；`restore(token:)` 支持从 `lesson-history-identity` 与 `reading-identity` 无缝迁移用户名摘要。
- 双重代次保护：`generation` 阻断旧会话/旧账号的迟到写入，`clearGeneration` 阻断清空当前账号前的在途写入在清空完成后写回磁盘或内存。
- 原子写与安全防护：载荷文件与 `manifest.json` 均使用 `.atomic` 原子写入；强制校验 64 位小写 hex 摘要与 `blobs/` 相对路径防路径穿越；目录扫描跳过符号链接，真实统计包含 `manifest.json` 与孤儿文件字节，损坏或版本不兼容的 `manifest.json` 安全降级并允许一键清空修复。
- O1 纪律：生产业务路径 0 处调用缓存写入接口，同时在 `OfflineCacheStore` 预留兼容 O2 契约的稳定原语（`saveLesson`、`loadLesson`、`storeAudio`、`audioFileURL`、`pin`、`unpin`、`clearCurrentAccount`，其中课文音频 `lessonMedia` 归 O2 写入）。`APISession.shared` 继续保持 `urlCache = nil` 禁用系统 HTTP 缓存。

本机为 Linux，缺少 Security/iOS SDK、Swift、Xcode 与 XcodeGen。上述 Keychain 与离线缓存 XCTest 需通过 GitHub Actions `.github/workflows/ios-tests.yml` 或 macOS + Xcode 执行确认。

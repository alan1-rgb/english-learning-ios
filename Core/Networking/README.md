# Networking 占位

此目录为后续网络层预留，目前没有 HTTP 客户端、请求、鉴权或重试逻辑。

API 地址统一从 `Core/Config.swift` 的 `Config.apiBaseURL` 配置。当前值使用保留的 `.invalid` 域名，表示尚未配置；占位页面不会访问它。真实密钥和 token 不应写入源码或提交到 Git。

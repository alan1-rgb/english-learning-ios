import Foundation

/// GET /me 和 PATCH /me/settings 返回同一种账号快照；本机朗读偏好不属于这份数据。
/// ID 保留服务端的字符串形式，版本使用 Int64，避免大整数经过浮点数转换后失去精度。
struct CurrentUserResponse: Decodable, Equatable {
    let id: String
    let username: String
    let timezone: String
    let dailyNewLimit: Int
    let settingsVersion: Int64
    let pendingTimezone: String?
    let timezoneEffectiveAt: String?

    /// 不根据设备时钟判断是否已经生效，也不在本机推算“明天零点”。
    /// 原始 ISO 8601 时间保留 Z 或偏移量，避免把服务器时间误显示成设备所在时区的时间。
    var pendingNotice: String? {
        guard let pendingTimezone = pendingTimezone else { return nil }
        let time = timezoneEffectiveAt ?? "服务端暂未返回，请刷新确认"
        return "待生效时区：\(pendingTimezone)\n生效时间（服务端）：\(time)"
    }
}

/// 服务在创建时绑定登录代次，退出或换账号后，旧页面不能借用新凭据修改设置。
struct SettingsService {
    private let client: APIClient

    init(client: APIClient) {
        self.client = client.scopedToCurrentSession()
    }

    func currentUser() async throws -> CurrentUserResponse {
        try await client.send(path: "api/v1/me")
    }

    func updateTimezone(_ timezone: String, expectedSettingsVersion: Int64) async throws -> CurrentUserResponse {
        // 后端只接受非负且小于 Long.MAX_VALUE 的版本；不能替缺失版本猜一个默认的 0。
        guard !timezone.isEmpty, expectedSettingsVersion >= 0, expectedSettingsVersion < Int64.max else {
            throw APIError.invalidRequest("时区或设置版本无效，请刷新账号设置。")
        }
        // 独立的请求结构保证恰好两个字段；不要把整个账号响应或本地偏好直接编码上传。
        struct Body: Encodable {
            let timezone: String
            let expectedSettingsVersion: Int64
        }
        return try await client.send(
            path: "api/v1/me/settings", method: .patch,
            body: Body(timezone: timezone, expectedSettingsVersion: expectedSettingsVersion),
            keyEncodingStrategy: .useDefaultKeys
        )
    }
}

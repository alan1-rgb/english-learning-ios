import Foundation
import Combine

/// 服务端快照与尚未提交的时区选择分开存放；选择新时区不会立即改变“当前有效时区”。
@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var user: CurrentUserResponse?
    @Published var selectedTimezone = ""
    @Published private(set) var isRefreshing = false
    @Published private(set) var isSaving = false
    @Published private(set) var needsRefresh = true
    @Published private(set) var conflictDetected = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage: String?

    private let service: SettingsService

    init(service: SettingsService) {
        self.service = service
    }

    var isBusy: Bool { isRefreshing || isSaving }

    var canSave: Bool {
        guard let user = user else { return false }
        // 有待生效修改时，选择当前有效时区也属于变更：后端会据此取消待生效修改。
        return !isBusy && !needsRefresh && !selectedTimezone.isEmpty
            && selectedTimezone != (user.pendingTimezone ?? user.timezone)
    }

    /// 系统提供 IANA 时区列表；额外保留服务端值，兼容设备与服务器时区数据库版本不同。
    var timezoneChoices: [String] {
        var identifiers = Set(TimeZone.knownTimeZoneIdentifiers)
        identifiers.insert("UTC")
        if let user = user {
            identifiers.insert(user.timezone)
            if let pending = user.pendingTimezone { identifiers.insert(pending) }
        }
        return identifiers.sorted()
    }

    func refresh() async {
        // GET 与 PATCH 互斥，防止较早发出的 GET 最后返回，把刚保存的版本覆盖掉。
        guard !isBusy else { return }
        isRefreshing = true
        needsRefresh = true
        errorMessage = nil
        statusMessage = nil
        defer { isRefreshing = false }
        do {
            try Task.checkCancellation()
            let response = try await service.currentUser()
            try Task.checkCancellation()
            apply(response)
        } catch is CancellationError {
            // 离页导致的取消不作为错误展示；未确认的快照仍不能用于保存。
        } catch {
            errorMessage = conflictDetected
                ? "账号设置已被其他设备修改，但最新设置读取失败。请刷新后重新选择时区。"
                : "账号设置读取失败，请检查网络后刷新。"
        }
    }

    func save() async {
        guard canSave, let user = user else { return }
        // 在 await 前固定草稿和版本，并立即锁住按钮；快速连点也只能发送一次 PATCH。
        let timezone = selectedTimezone
        isSaving = true
        needsRefresh = true
        conflictDetected = false
        errorMessage = nil
        statusMessage = nil
        defer { isSaving = false }
        do {
            try Task.checkCancellation()
            let response = try await service.updateTimezone(timezone, expectedSettingsVersion: user.settingsVersion)
            try Task.checkCancellation()
            apply(response)
            statusMessage = response.pendingTimezone == nil
                ? "账号设置已保存，当前以服务端返回的时区为准。"
                : "时区变更已保存，将按服务端返回的时间生效。"
        } catch is CancellationError {
            // PATCH 取消不代表服务器没有写入；保留 needsRefresh，必须重新读取后才能再次修改。
        } catch APIError.http(let status, _, _) where status == 409 {
            conflictDetected = true
            // 冲突只触发一次 GET，绝不自动把用户的旧选择套到新版本上再次 PATCH。
            // 这里保持 isSaving，整个“保存 → 冲突 → 重新读取”期间都禁止其他读写请求。
            do {
                try Task.checkCancellation()
                let response = try await service.currentUser()
                try Task.checkCancellation()
                apply(response)
            } catch is CancellationError {
                // 提示保留；用户返回页面或点击刷新后才能继续。
            } catch {
                errorMessage = "账号设置已被其他设备修改，但最新设置读取失败。请刷新后重新选择时区。"
            }
        } catch {
            // 断网或损坏的成功响应都可能发生在服务器写入之后，不能直接用旧版本重复保存。
            errorMessage = "保存未确认，请刷新账号设置后重试。"
        }
    }

    private func apply(_ response: CurrentUserResponse) {
        // 用完整回执替换快照，不自行递增版本，也不把选中的值当作已经生效。
        user = response
        selectedTimezone = response.pendingTimezone ?? response.timezone
        needsRefresh = false
    }
}

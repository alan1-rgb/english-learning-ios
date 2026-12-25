import Combine
import Foundation
import SwiftUI

/// 本机显示外观偏好（深色模式开关），与账号无关、不上传服务端。
/// 默认不强制覆盖系统外观（darkModeOverride == nil），保留 iOS 跟随系统的能力；
/// 一旦用户在「偏好设置 -> 显示 -> 深色模式」中手动切换，则立即写入本机并全局生效。
@MainActor
final class AppDisplayPreferences: ObservableObject {
    /// 全应用共享的单例，供入口根视图与偏好设置页共同观察。
    static let shared = AppDisplayPreferences()
    /// 保存在 UserDefaults 中的键名，采用带前缀的稳定键名防止与其他配置冲突。
    static let darkModeStorageKey = "english-learning:display:dark-mode"

    /// 手动选择的深色模式覆盖值：
    /// - nil：跟随系统外观；
    /// - true：强制深色模式；
    /// - false：强制浅色模式。
    @Published private(set) var darkModeOverride: Bool?
    /// 新键保存三主题；旧版布尔键仍能迁移，且不覆盖新选择。
    static let themeStorageKey = "english-learning:display:theme"
    @Published private(set) var themeOverride: AppTheme?

    /// 用于以 JSON 格式安全读写 Bool 的轻量结构。
    /// 相比直接读 UserDefaults 的 object(forKey:)，JSON 解码能严格区分真正的布尔值与字符串 "true"、数字 1 或损坏数据。
    private struct StoredPreference: Codable {
        let darkMode: Bool
    }

    private let defaults: UserDefaults

    /// 支持在单元测试中注入隔离的 UserDefaults suite，避免污染开发者或真实用户的标准配置。
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let legacy = Self.readStoredDarkMode(from: defaults)
        themeOverride = defaults.string(forKey: Self.themeStorageKey).flatMap(AppTheme.init(rawValue:))
            ?? legacy.map { $0 ? .darkOLED : .light }
        darkModeOverride = themeOverride?.isDark
    }

    /// 供 SwiftUI `.preferredColorScheme(_:)` 直接消费的颜色方案：nil 表示继续跟随系统。
    var preferredColorScheme: ColorScheme? {
        guard let darkModeOverride else { return nil }
        return darkModeOverride ? .dark : .light
    }

    /// 结合当前系统实际解析出的外观，计算「深色模式」开关此刻应显示为开还是关。
    /// - Parameter resolvedSystemScheme: SwiftUI 环境提供的当前外观（.light 或 .dark）。
    func isDark(resolvedSystemScheme: ColorScheme) -> Bool {
        darkModeOverride ?? (resolvedSystemScheme == .dark)
    }

    /// 用户手动切换「深色模式」开关时调用，立即更新内存状态并持久化到本机 UserDefaults。
    func setDarkMode(_ enabled: Bool) {
        setTheme(enabled ? .darkOLED : .light)
    }

    /// 选择 nil 恢复跟随系统，同时清除旧键，避免下次启动误恢复旧主题。
    func setTheme(_ theme: AppTheme?) {
        themeOverride = theme
        darkModeOverride = theme?.isDark
        defaults.set(theme?.rawValue, forKey: Self.themeStorageKey)
        defaults.removeObject(forKey: Self.darkModeStorageKey)
    }

    /// 清除本机手动覆盖，恢复跟随系统外观（主要用于测试或未来重置入口）。
    func resetToSystem() {
        setTheme(nil)
    }

    /// 从 UserDefaults 读取并校验已保存的深色模式配置；任何损坏或非布尔值都安全回退为 nil。
    private static func readStoredDarkMode(from defaults: UserDefaults) -> Bool? {
        guard let data = defaults.data(forKey: darkModeStorageKey),
              let stored = try? JSONDecoder().decode(StoredPreference.self, from: data) else {
            return nil
        }
        return stored.darkMode
    }
}

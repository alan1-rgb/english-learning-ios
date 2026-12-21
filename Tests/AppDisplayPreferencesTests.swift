import Foundation
import SwiftUI
import XCTest
@testable import EnglishLearning

/// 验证本机深色模式偏好的默认值、持久化、跨实例恢复与非法数据回退逻辑。
@MainActor
final class AppDisplayPreferencesTests: XCTestCase {
    func testDefaultsToFollowingSystemAppearance() throws {
        let defaults = try isolatedDefaults()
        let preferences = AppDisplayPreferences(defaults: defaults)
        // 未手动切换前必须保持 nil，避免在启动时覆盖系统明暗模式。
        XCTAssertNil(preferences.darkModeOverride)
        XCTAssertNil(preferences.preferredColorScheme)
        XCTAssertFalse(preferences.isDark(resolvedSystemScheme: .light))
        XCTAssertTrue(preferences.isDark(resolvedSystemScheme: .dark))
    }

    func testManualDarkAndLightSelectionPersistsAcrossInstances() throws {
        let defaults = try isolatedDefaults()
        let preferences = AppDisplayPreferences(defaults: defaults)

        preferences.setDarkMode(true)
        XCTAssertEqual(preferences.darkModeOverride, true)
        XCTAssertEqual(preferences.preferredColorScheme, .dark)
        XCTAssertTrue(preferences.isDark(resolvedSystemScheme: .light))

        let restartedDark = AppDisplayPreferences(defaults: defaults)
        XCTAssertEqual(restartedDark.darkModeOverride, true)
        XCTAssertEqual(restartedDark.preferredColorScheme, .dark)

        restartedDark.setDarkMode(false)
        XCTAssertEqual(restartedDark.darkModeOverride, false)
        XCTAssertEqual(restartedDark.preferredColorScheme, .light)
        XCTAssertFalse(restartedDark.isDark(resolvedSystemScheme: .dark))

        let restartedLight = AppDisplayPreferences(defaults: defaults)
        XCTAssertEqual(restartedLight.darkModeOverride, false)
        XCTAssertEqual(restartedLight.preferredColorScheme, .light)

        restartedLight.resetToSystem()
        let afterReset = AppDisplayPreferences(defaults: defaults)
        XCTAssertNil(afterReset.darkModeOverride)
        XCTAssertNil(afterReset.preferredColorScheme)
    }

    func testCorruptOrNonBooleanStoredValuesFallBackToSystem() throws {
        let defaults = try isolatedDefaults()
        let corruptValues: [Any] = [
            "true",
            "false",
            1,
            0,
            Data("not-json".utf8),
            Data("{}".utf8),
            Data(#"{"darkMode":"true"}"#.utf8),
            Data(#"{"darkMode":1}"#.utf8),
            Data(#"{"darkMode":null}"#.utf8)
        ]
        for value in corruptValues {
            defaults.set(value, forKey: AppDisplayPreferences.darkModeStorageKey)
            let restored = AppDisplayPreferences(defaults: defaults)
            XCTAssertNil(restored.darkModeOverride, "损坏或非布尔值不能被误判为手动深浅色覆盖")
            XCTAssertNil(restored.preferredColorScheme)
        }
    }

    /// 每个测试使用随机 UserDefaults suite 并在结束后彻底清理，避免影响其他测试或真实配置。
    private func isolatedDefaults() throws -> UserDefaults {
        let name = "AppDisplayPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }
}

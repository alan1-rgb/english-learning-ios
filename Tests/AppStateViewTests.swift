import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 使用 UIHostingController 测量真实 SwiftUI 布局，验证 AppStateView 三态与 SettingsView
/// 在常规字号、辅助大字号（.accessibility3）以及浅色/深色外观下的最小高度与不裁切约束。
@MainActor
final class AppStateViewTests: XCTestCase {
    func testStandardStatesHonorPrototypeMinimumHeightAndExpandForAccessibility() {
        let samples: [AppStateView] = [
            .loading(message: "正在加载课程…"),
            .empty(
                symbol: "bookmark",
                title: "这里还没有单词",
                message: "开始阅读或查词后，你的生词会自动保存在这里。",
                actionTitle: "去查词",
                action: {}
            ),
            .error(
                title: "暂时无法加载",
                message: "网络连接中断，你的学习进度已保留。",
                actionTitle: "重试",
                action: {}
            )
        ]

        let width: CGFloat = 343
        let proposed = CGSize(width: width, height: 10_000)
        for sample in samples {
            for scheme in [ColorScheme.light, .dark] {
                let normal = UIHostingController(
                    rootView: sample
                        .environment(\.dynamicTypeSize, .large)
                        .environment(\.colorScheme, scheme)
                        .fixedSize(horizontal: false, vertical: true)
                )
                let accessible = UIHostingController(
                    rootView: sample
                        .environment(\.dynamicTypeSize, .accessibility3)
                        .environment(\.colorScheme, scheme)
                        .fixedSize(horizontal: false, vertical: true)
                )

                let normalSize = normal.sizeThatFits(in: proposed)
                let accessibleSize = accessible.sizeThatFits(in: proposed)

                XCTAssertLessThanOrEqual(normalSize.width, width + 1)
                XCTAssertGreaterThanOrEqual(normalSize.height, 230, "标准状态卡片必须满足原型 230pt 最小高度")
                XCTAssertLessThanOrEqual(accessibleSize.width, width + 1)
                XCTAssertGreaterThanOrEqual(accessibleSize.height, normalSize.height, "辅助大字号下状态卡片不得被固定高度裁切")
            }
        }
    }

    func testCompactStatesRemainShorterThanStandardWhilePreservingLegibility() {
        let width: CGFloat = 343
        let proposed = CGSize(width: width, height: 10_000)
        let compactLoading = UIHostingController(
            rootView: AppStateView.loading(message: "正在读取课程…", compact: true)
                .environment(\.dynamicTypeSize, .large)
                .fixedSize(horizontal: false, vertical: true)
        )
        let size = compactLoading.sizeThatFits(in: proposed)
        XCTAssertLessThanOrEqual(size.width, width + 1)
        XCTAssertGreaterThanOrEqual(size.height, 140)
        XCTAssertLessThan(size.height, 230, "紧凑子区块状态卡片应小于整页 230pt 最小高度")
    }

    /// 账号区包含可重试的长错误提示。把新旧背景放在相同宽度和字号下测量，
    /// 既能发现重复添加卡片内距，也能发现重建状态时漏传 compact 导致的高度变化。
    func testAccountGlassPreservesStateLayoutAtAccessibilitySizes() {
        let samples: [AppStateView] = [
            .loading(message: "正在读取账号设置…", compact: true),
            .error(title: "账号设置加载失败", message: "请核对当前时区后刷新账号设置。",
                   actionTitle: "刷新账号设置", compact: true, action: {}),
            .empty(symbol: "person.crop.circle", title: "尚未读取账号设置", message: "登录后可同步设置。")
        ]
        let proposal = CGSize(width: 288, height: 10_000)
        for sample in samples {
            for size in [DynamicTypeSize.large, .accessibility3] {
                let original = UIHostingController(rootView: sample.environment(\.dynamicTypeSize, size)
                    .fixedSize(horizontal: false, vertical: true))
                let glass = UIHostingController(rootView: sample.glassStateCard().environment(\.dynamicTypeSize, size)
                    .fixedSize(horizontal: false, vertical: true))
                let before = original.sizeThatFits(in: proposal)
                let after = glass.sizeThatFits(in: proposal)
                XCTAssertEqual(after.width, before.width, accuracy: 0.5)
                XCTAssertEqual(after.height, before.height, accuracy: 0.5)
                XCTAssertGreaterThanOrEqual(after.height, sample.compact ? 140 : 230)
            }
        }
    }

    func testSettingsViewRendersAcrossColorSchemesAndAccessibilityTypeSizes() throws {
        let suiteName = "AppStateViewTests.Settings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }

        let store = InMemoryTokenStore()
        let client = APIClient(tokenStore: store)
        let session = AuthSession(tokenStore: store, service: AuthService(client: client))
        let display = AppDisplayPreferences(defaults: defaults)
        let chat = ChatReplyPreferences(defaults: defaults)

        let width: CGFloat = 375
        let proposed = CGSize(width: width, height: 812)
        // 保留跟随系统的两种模式，再用浅色系统配深蓝覆盖测试手动主题的优先级。
        let appearances: [(ColorScheme, AppTheme?)] = [(.light, nil), (.dark, nil), (.light, .darkTinted)]
        for (scheme, overrideTheme) in appearances {
            for typeSize in [DynamicTypeSize.large, .accessibility3] {
                let host = UIHostingController(
                    rootView: NavigationStack {
                        SettingsView(
                            service: SettingsService(client: client),
                            displayPreferences: display,
                            chatPreferences: chat
                        )
                        .environmentObject(session)
                    }
                    .environment(\.colorScheme, scheme)
                    .environment(\.appThemeOverride, overrideTheme)
                    .environment(\.dynamicTypeSize, typeSize)
                )
                let size = host.sizeThatFits(in: proposed)
                XCTAssertGreaterThan(size.width, 0)
                XCTAssertLessThanOrEqual(size.width, width + 1)
                XCTAssertGreaterThan(size.height, 0)
            }
        }
    }
}

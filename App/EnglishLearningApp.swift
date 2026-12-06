import SwiftUI

/// @main 指定 App 的唯一入口；WindowGroup 负责创建系统窗口并显示根页面。
@main
@MainActor
struct EnglishLearningApp: App {
    @StateObject private var session: AuthSession

    init() {
        // 生产环境只创建一份 Keychain 存储，登录写入和后续 Bearer 读取使用同一个实例。
        let tokenStore = KeychainTokenStore()
        let client = APIClient(tokenStore: tokenStore)
        _session = StateObject(wrappedValue: AuthSession(tokenStore: tokenStore, service: AuthService(client: client)))
    }

    var body: some Scene {
        WindowGroup {
            AuthRootView(session: session)
                // tint 同时应用到未来的原生控件，颜色随 Asset Catalog 的外观自动切换。
                .tint(Tokens.Colors.primary)
        }
    }
}

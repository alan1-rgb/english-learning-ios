import SwiftUI

/// @main 指定 App 的唯一入口；WindowGroup 负责创建系统窗口并显示根页面。
@main
struct EnglishLearningApp: App {
    var body: some Scene {
        WindowGroup {
            RootTabView()
                // tint 同时应用到未来的原生控件，颜色随 Asset Catalog 的外观自动切换。
                .tint(Tokens.Colors.primary)
        }
    }
}

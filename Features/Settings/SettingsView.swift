import SwiftUI

/// 设置模块保留独立空页；本阶段不接入导航，确保底部仍然只有五个入口。
struct SettingsView: View {
    var body: some View {
        PlaceholderPage(title: "设置", message: "暂无设置项。")
    }
}

// 设置页暂时没有运行时入口，可在 Xcode Canvas 中单独预览。
struct SettingsView_Previews: PreviewProvider {
    static var previews: some View {
        SettingsView()
    }
}

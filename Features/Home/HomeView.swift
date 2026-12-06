import SwiftUI

/// 首页仍保留业务占位，从右上角进入设置，底部导航继续保持原有的五个 Tab。
struct HomeView: View {
    var body: some View {
        NavigationStack {
            PlaceholderPage(title: "首页", message: "暂无首页内容。")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        NavigationLink {
                            SettingsView()
                        } label: {
                            Label("设置", systemImage: "gearshape")
                        }
                        .accessibilityIdentifier("home.settings")
                    }
                }
        }
    }
}

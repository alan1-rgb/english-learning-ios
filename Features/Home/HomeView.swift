import SwiftUI

/// 首页模块的独立入口；目前只复用空状态组件，后续内容在本目录内扩展。
struct HomeView: View {
    var body: some View {
        PlaceholderPage(title: "首页", message: "暂无首页内容。")
    }
}

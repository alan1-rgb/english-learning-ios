import SwiftUI

/// 首页入口与 hub 内入口共用同一种 Speaker 卡片，只负责展示，不在组件里决定跳转方式。
/// 标题和说明使用垂直排版，让辅助大字号可以自然换行，而不是被固定卡片高度截断。
struct HubCard: View {
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        // SpeakerGroupRow 已经有行内距，只替换背景，避免再多出一圈 16pt 留白。
        SpeakerGroupRow(title: title, subtitle: subtitle, symbol: symbol)
            .glassContentBackground(.compactGroup)
    }
}

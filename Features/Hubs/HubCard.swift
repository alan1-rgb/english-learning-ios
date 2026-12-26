import SwiftUI

/// 首页入口与 hub 内入口共用同一种 Speaker 卡片，只负责展示，不在组件里决定跳转方式。
/// 标题和说明使用垂直排版，让辅助大字号可以自然换行，而不是被固定卡片高度截断。
struct HubCard: View {
    @Environment(\.appPalette) private var palette
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        // 独立入口只比同组行多一层卡片底色，不再复制一套图标、文字与触摸区布局。
        SpeakerGroupRow(title: title, subtitle: subtitle, symbol: symbol)
            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius))
    }
}

import SwiftUI

/// Speaker 普通信息卡片的共同容器，负责留白、灰色表面和圆角。
/// 课程单卡实测圆角为 12，但本阶段要求保留 card 令牌 16；不能偷偷修改令牌来追齐单个变体。
/// 其他卡片的精确尺寸未读到，因此沿用 Tokens.Spacing.md，不把课程卡高度推广到信息卡。
private struct AppCardStyle: ViewModifier {
    // 从所在页面读取主题，切换外观时不用重建按钮、输入框或卡片。
    @Environment(\.appPalette) private var palette
    func body(content: Content) -> some View {
        content
            .padding(Tokens.Spacing.md)
            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
    }
}

extension View {
    /// 页面只编排内容；此修饰器自带内边距，调用前不需要再次添加整卡 padding。
    /// 消息气泡、翻转闪卡等有独立形态的组件不套用此容器。
    func speakerCard() -> some View {
        modifier(AppCardStyle())
    }
}

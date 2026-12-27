import CoreGraphics
import SwiftUI

/// 只负责聊天气泡的静态表面，不创建采样器，也不持有消息或业务状态。
enum ChatBubbleSurface {
    // 四套颜色只在进程首次使用时生成，避免长列表每条消息都重新采样。
    private static let lightRim = makeRimColors(dark: false, increased: false)
    private static let lightRimIncreased = makeRimColors(dark: false, increased: true)
    private static let darkRim = makeRimColors(dark: true, increased: false)
    private static let darkRimIncreased = makeRimColors(dark: true, increased: true)

    /// 渐变的每个端点都要满足正文对比度；取较暗端点是稳妥的同色相兜底。
    static func outgoingForeground(palette: ThemePalette) -> ThemeColorSpec {
        let candidates = [ThemeColorSpec(hex: 0x000000), ThemeColorSpec(hex: 0xFFFFFF)]
        return candidates.first { foreground in
            [palette.outgoingBubbleStart, palette.outgoingBubbleEnd].allSatisfy {
                foreground.contrastRatio(over: $0) >= 4.5
            }
        } ?? ThemeColorSpec(hex: 0x000000)
    }

    /// 通过实际边缘法线取 G1 静态光层颜色；每个气泡最多生成五个颜色，不逐像素扫描轮廓。
    static func rimColors(dark: Bool, increased: Bool) -> [Color] {
        if dark { return increased ? darkRimIncreased : darkRim }
        return increased ? lightRimIncreased : lightRim
    }

    private static func makeRimColors(dark: Bool, increased: Bool) -> [Color] {
        let normals: [CGVector] = [
            CGVector(dx: -0.707, dy: -0.707),
            CGVector(dx: 0, dy: -1),
            CGVector(dx: 1, dy: 0),
            CGVector(dx: 0.707, dy: 0.707),
            CGVector(dx: -0.707, dy: 0.707)
        ]
        return normals.map { normal in
            let sample = GlassOptics.Sample(normal: normal, distance: 1.4)
            let rim = sample.rimColor(pixel: 1, dark: dark, increased: increased)
            return (rim.white ? Color.white : Color.black).opacity(rim.alpha)
        }
    }
}

/// 固定栏使用 G1 共享玻璃材质；背景禁用命中，确保点击始终落在真实按钮上。
struct ChatGlassChrome<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .appGlassCapsule(interactive: false)
    }
}

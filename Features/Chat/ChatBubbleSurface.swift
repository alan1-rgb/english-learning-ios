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

/// 填色和内边线共用一个轮廓。此层没有点击区域，也不会参与正文或按钮的排版。
struct ChatBubblePaint: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: ChatBubbleShape
    let allowsMotion: Bool
    var failed = false

    var body: some View {
        ZStack {
            if failed {
                shape.fill(palette.error.color.opacity(0.10))
                shape.strokeBorder(palette.error.color.opacity(0.55), lineWidth: 1)
            } else {
                if shape.isUser {
                    shape.fill(LinearGradient(
                        colors: [palette.outgoingBubbleStart.color, palette.outgoingBubbleEnd.color],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                } else {
                    shape.fill(palette.incomingBubble.color)
                }
                let rim = LinearGradient(
                    colors: ChatBubbleSurface.rimColors(dark: palette.background.relativeLuminance < 0.5,
                                                       increased: contrast == .increased),
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                shape.strokeBorder(rim, lineWidth: Tokens.Separator.hairlineWidth(displayScale: displayScale))
            }
        }
        // 修饰符从外往内处理事务：先清掉滚动定位的动画，再只给轮廓进度加弹簧。
        // 方向或有尾状态变化时，调用方换掉绘制层；旧轮廓直接消失，不与新轮廓叠画。
        .appAnimation(Tokens.Motion.contextMorph, value: shape.progress, reduceMotion: !allowsMotion || failed)
        .transaction { $0.animation = nil }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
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

import SwiftUI

/// 首页的纯装饰海岸插画。父视图决定尺寸，例如 HomeScene().frame(height: 186)。
/// 坐标来自原型的 240×186 画布；只保留形状，所有颜色均使用 Speaker 动态令牌。
struct HomeScene: View {
    // 保留原型的场景差异：0 是灯塔海岸；1 的太阳更大，并隐藏灯塔和旁边的小屋。
    var type: Int = 0

    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            var drawing = context
            // 对应 SVG 的 xMidYMid slice：取较大的缩放比例铺满区域，再让画面中心对齐。
            // 超出区域的部分会被下方 clipped() 裁掉，所以景物不会被拉宽或压扁。
            let scale = max(size.width / 240, size.height / 186)
            drawing.translateBy(x: (size.width - 240 * scale) / 2,
                                y: (size.height - 186 * scale) / 2)
            drawing.scaleBy(x: scale, y: scale)

            // Canvas 后画的形状会盖在先画的形状上，因此这里保持原型从远到近的顺序。
            drawSky(in: drawing)
            drawSea(in: drawing)
            drawCoast(in: drawing)
            if type != 1 { drawLighthouse(in: drawing) }
            drawForeground(in: drawing)
        }
        .clipped()
        // 插画不承载操作或信息：点击交给外层卡片，VoiceOver 也无需朗读它。
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawSky(in context: GraphicsContext) {
        // 默认场景的天空在原型中透明，露出父视图底色；其他场景才填充天空。
        if type != 0 {
            context.fill(Path(CGRect(x: 0, y: 0, width: 240, height: 186)),
                         with: .color(Tokens.Colors.surfaceBlue))
        }
        let radius: CGFloat = type == 0 ? 24 : 33
        let sunX: CGFloat = type == 0 ? 150 : 132
        context.fill(Path(ellipseIn: CGRect(x: sunX - radius, y: 63 - radius,
                                           width: radius * 2, height: radius * 2)),
                     with: .color(Tokens.Colors.card))

        // 二次贝塞尔曲线由终点和控制点确定；控制点把云顶向上拉，形成柔和的弧线。
        let clouds = Path { path in
            path.move(to: CGPoint(x: 35, y: 63))
            path.addQuadCurve(to: CGPoint(x: 47, y: 55), control: CGPoint(x: 35, y: 54))
            path.addQuadCurve(to: CGPoint(x: 74, y: 52), control: CGPoint(x: 57, y: 33))
            path.addQuadCurve(to: CGPoint(x: 91, y: 63), control: CGPoint(x: 87, y: 51))
            path.move(to: CGPoint(x: 192, y: 48))
            path.addQuadCurve(to: CGPoint(x: 206, y: 39), control: CGPoint(x: 197, y: 38))
            path.addQuadCurve(to: CGPoint(x: 229, y: 39), control: CGPoint(x: 218, y: 19))
            path.addQuadCurve(to: CGPoint(x: 246, y: 48), control: CGPoint(x: 243, y: 35))
        }
        context.fill(clouds, with: .color(Tokens.Colors.onPrimary.opacity(0.78)))

        // 两层远山共用主色，以透明度区分远近；令牌会随系统明暗外观自动更新。
        context.fill(polygon([(0, 117), (38, 77), (60, 94), (102, 58), (132, 89),
                              (175, 72), (240, 111), (240, 154), (0, 154)]),
                     with: .color(Tokens.Colors.primary.opacity(0.28)))
        context.fill(polygon([(0, 125), (53, 98), (66, 99), (124, 74), (156, 101),
                              (210, 89), (240, 111), (240, 132), (0, 132)]),
                     with: .color(Tokens.Colors.primary.opacity(0.49)))
        context.fill(polygon([(91, 68), (102, 58), (114, 71), (103, 66), (98, 70), (97, 66)]),
                     with: .color(Tokens.Colors.onPrimary))
    }

    private func drawSea(in context: GraphicsContext) {
        context.fill(Path(CGRect(x: 0, y: 112, width: 240, height: 74)),
                     with: .color(Tokens.Colors.primary.opacity(0.68)))
        context.fill(polygon([(0, 112), (240, 112), (194, 116), (77, 116), (145, 120),
                              (20, 127), (96, 131), (0, 140)]),
                     with: .color(Tokens.Colors.surfaceBlue.opacity(0.65)))

        // 每段波纹单独起笔，避免相邻线段被意外连接；圆形线帽对应原型的 round。
        let ripples = Path { path in
            let segments: [(CGFloat, CGFloat, CGFloat)] = [
                (57, 113, 144), (66, 115, 139), (85, 124, 149),
                (121, 159, 131), (54, 87, 119)
            ]
            for (x1, x2, y) in segments {
                path.move(to: CGPoint(x: x1, y: y))
                path.addLine(to: CGPoint(x: x2, y: y))
            }
        }
        context.stroke(ripples, with: .color(Tokens.Colors.onPrimary.opacity(0.78)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
        context.fill(polygon([(94, 129), (94, 104), (80, 129)]),
                     with: .color(Tokens.Colors.onPrimary))
        context.fill(polygon([(97, 129), (97, 110), (105, 129)]),
                     with: .color(Tokens.Colors.onPrimary))
        context.fill(polygon([(78, 131), (108, 131), (103, 135), (84, 135)]),
                     with: .color(Tokens.Colors.primary))
    }

    private func drawCoast(in context: GraphicsContext) {
        context.fill(polygon([(132, 119), (159, 98), (196, 91), (240, 81), (240, 186),
                              (100, 186), (145, 170), (178, 146), (120, 140)]),
                     with: .color(Tokens.Colors.primary))
        context.fill(polygon([(127, 126), (169, 110), (227, 106), (172, 117),
                              (145, 130), (171, 136), (123, 139)]),
                     with: .color(Tokens.Colors.textPrimary.opacity(0.25)))

        // 海岸上沿和细窄步道沿用原型的曲线，两端闭合后形成可填充的带状区域。
        let shore = Path { path in
            path.move(to: CGPoint(x: 99, y: 128))
            path.addQuadCurve(to: CGPoint(x: 240, y: 86), control: CGPoint(x: 139, y: 84))
            path.addLine(to: CGPoint(x: 240, y: 107))
            path.addQuadCurve(to: CGPoint(x: 99, y: 128), control: CGPoint(x: 159, y: 100))
            path.closeSubpath()
        }
        context.fill(shore, with: .color(Tokens.Colors.surfaceBlue))
        let trail = Path { path in
            path.move(to: CGPoint(x: 130, y: 116))
            path.addQuadCurve(to: CGPoint(x: 240, y: 100), control: CGPoint(x: 181, y: 96))
            path.addLine(to: CGPoint(x: 240, y: 105))
            path.addQuadCurve(to: CGPoint(x: 130, y: 116), control: CGPoint(x: 190, y: 100))
            path.closeSubpath()
        }
        context.fill(trail, with: .color(Tokens.Colors.background.opacity(0.85)))
    }

    private func drawLighthouse(in context: GraphicsContext) {
        context.fill(polygon([(157, 100), (164, 49), (178, 49), (185, 100)]),
                     with: .color(Tokens.Colors.card))
        context.fill(polygon([(172, 49), (176, 100), (185, 100), (178, 49)]),
                     with: .color(Tokens.Colors.primary.opacity(0.25)))
        context.fill(polygon([(161, 70), (181, 70), (183, 82), (159, 82)]),
                     with: .color(Tokens.Colors.primary))

        // 灯室既填色又描边；栏杆和顶部短杆是开放线段，只描边，不把它们闭合。
        let lantern = polygon([(165, 48), (165, 35), (177, 35), (177, 48)])
        context.fill(lantern, with: .color(Tokens.Colors.onPrimary))
        var railings = lantern
        railings.move(to: CGPoint(x: 160, y: 51))
        railings.addLine(to: CGPoint(x: 182, y: 51))
        railings.move(to: CGPoint(x: 171, y: 24))
        railings.addLine(to: CGPoint(x: 171, y: 31))
        context.stroke(railings, with: .color(Tokens.Colors.textPrimary), lineWidth: 2.5)
        context.fill(polygon([(159, 36), (171, 27), (183, 36)]),
                     with: .color(Tokens.Colors.primary))
        context.fill(Path(CGRect(x: 169, y: 89, width: 5, height: 10)),
                     with: .color(Tokens.Colors.textPrimary))
        context.fill(Path(CGRect(x: 169, y: 56, width: 4, height: 7)),
                     with: .color(Tokens.Colors.textPrimary))
        context.fill(Path(CGRect(x: 184, y: 84, width: 17, height: 13)),
                     with: .color(Tokens.Colors.card))
        context.fill(polygon([(179, 85), (192, 75), (205, 85)]),
                     with: .color(Tokens.Colors.primary))
    }

    private func drawForeground(in context: GraphicsContext) {
        let foreground = Path { path in
            path.move(to: CGPoint(x: 137, y: 168))
            path.addQuadCurve(to: CGPoint(x: 241, y: 120), control: CGPoint(x: 173, y: 128))
            path.addLine(to: CGPoint(x: 241, y: 188))
            path.addLine(to: CGPoint(x: 62, y: 188))
            path.closeSubpath()
        }
        // 主色之上叠一层文字色，把前景与海面分开；两层都来自现有令牌。
        context.fill(foreground, with: .color(Tokens.Colors.primary))
        context.fill(foreground, with: .color(Tokens.Colors.textPrimary.opacity(0.30)))

        let tree = polygon([(0, -61), (-11, -37), (-6, -37), (-17, -17), (-10, -17),
                            (-20, 0), (20, 0), (10, -17), (17, -17), (6, -37), (11, -37)])
        for (index, x) in [214, 225, 236, 195, 150].enumerated() {
            // 复制绘图上下文后只移动这一棵树；变换不会累积到下一棵或后面的飞鸟上。
            var treeContext = context
            treeContext.translateBy(x: CGFloat(x), y: index < 3 ? 96 : 156)
            let scale = 0.55 + CGFloat(index) * 0.11
            treeContext.scaleBy(x: scale, y: scale)
            treeContext.fill(tree, with: .color(Tokens.Colors.primary))
        }

        let birds = Path { path in
            path.move(to: CGPoint(x: 81, y: 35))
            path.addQuadCurve(to: CGPoint(x: 90, y: 39), control: CGPoint(x: 87, y: 34))
            path.addQuadCurve(to: CGPoint(x: 99, y: 32), control: CGPoint(x: 93, y: 32))
            path.move(to: CGPoint(x: 104, y: 45))
            path.addQuadCurve(to: CGPoint(x: 110, y: 48), control: CGPoint(x: 108, y: 45))
            path.addQuadCurve(to: CGPoint(x: 116, y: 43), control: CGPoint(x: 111, y: 43))
            path.move(to: CGPoint(x: 110, y: 26))
            path.addQuadCurve(to: CGPoint(x: 118, y: 30), control: CGPoint(x: 115, y: 26))
            path.addQuadCurve(to: CGPoint(x: 125, y: 24), control: CGPoint(x: 120, y: 24))
        }
        context.stroke(birds, with: .color(Tokens.Colors.textPrimary.opacity(0.75)),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    /// 将按顺序排列的坐标连接并闭合。小型多边形共用此方法，便于逐点核对原型。
    private func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: CGPoint(x: first.0, y: first.1))
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: point.0, y: point.1))
            }
            path.closeSubpath()
        }
    }
}

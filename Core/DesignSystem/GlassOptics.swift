import CoreImage
import Foundation

/// 图片是不可变的；rect 使用 UIKit 左上角原点，已经减掉局部截图的起点，单位为像素（1px/pt）。
struct GlassSnapshot: @unchecked Sendable {
    let image: CGImage
    let rect: CGRect
}

enum GlassOptics {
    // 位移带宽与峰值用逻辑点表示；截图是 1px/pt，因此标定和像素图中要明确换算。
    static let band: CGFloat = 10
    static let amplitude: CGFloat = 3.5
    static let rimCore: CGFloat = 1
    static let rimDepth: CGFloat = 2.5
    static let blurRadiusPixels: CGFloat = 1.8

    static var maximumOffset: CGFloat { amplitude }

    struct Sample {
        let normal: CGVector
        let distance: CGFloat

        var t: CGFloat { min(1, max(0, distance / band)) }

        /// 注意这里求的是“去哪里取颜色”，不是把原像素推向哪里。往内取色，特征就向外移动。
        var offset: CGVector {
            let shift = -amplitude * 4 * t * (1 - t)
            return CGVector(dx: shift * normal.dx, dy: shift * normal.dy)
        }

        /// 与折射进度 t 无关：改变采样带宽时，静止边光的明暗不能跟着变化。
        /// 法线朝左上时为 +1，朝右下时为 -1。平方后光斑更集中，交界处斜率仍为零。
        var illumination: CGFloat { -0.6 * normal.dx - 0.8 * normal.dy }

        func rimColor(pixel: CGFloat, dark: Bool, increased: Bool) -> (white: Bool, alpha: CGFloat) {
            let light = max(0, illumination), shade = max(0, -illumination)
            // 像素中心距外缘不足半个像素时按覆盖率降亮，边光只向内绘制。
            let coverage = min(1, 0.5 + distance / pixel)
            let progress = max(0, (distance - rimCore) / (GlassOptics.rimDepth - rimCore))
            if dark {
                let base: CGFloat = increased ? 0.32 : 0.24
                let peak = min(0.58, base + (0.58 - base) * light * light + (max(0.36, base) - base) * shade * shade)
                // 前 1pt 保留核心，之后用两端斜率为零的曲线收尾，不形成第二道实线。
                return (true, coverage * peak * (1 - progress * progress * (3 - 2 * progress)))
            }
            if distance < 1 {
                let base: CGFloat = increased ? 0.22 : 0.14
                let innerCoverage = min(1, 0.5 + (1 - distance) / pixel)
                return (false, coverage * innerCoverage * (base + (0.26 - base) * shade * shade))
            }
            // 浅色的白高光与外侧黑线占用不同像素，避免在白底同一个位置相互抵消。
            let glow = sin(.pi * progress)
            return (true, 0.55 * (0.25 + 0.75 * light * light) * glow * glow)
        }
    }

    static func sample(_ p: CGPoint, in size: CGSize) -> Sample {
        // 把点投影到中轴线段。水平胶囊的 y 固定在中线，竖直胶囊则反过来，正圆退化为一点。
        let radius = min(size.width, size.height) / 2
        let x = p.x - min(size.width - radius, max(radius, p.x))
        let y = p.y - min(size.height - radius, max(radius, p.y))
        let length = hypot(x, y)
        let normal = length > 0 ? CGVector(dx: x / length, dy: y / length) : .zero
        return Sample(normal: normal, distance: radius - length)
    }

    /// 轮廓宽度以 pt 表示，生成位图时才乘屏幕倍率，不能把 3x 屏上的 3px 当成 3pt。
    /// 按物理屏幕像素制作透明轮廓，不依赖采样纹理。使用预乘 alpha，保证 source-over 合成正确。
    static func rim(size: CGSize, scale: CGFloat, dark: Bool, increased: Bool) -> CGImage? {
        guard size.width > 0, size.height > 0, scale >= 1,
              max(size.width, size.height) * scale <= 4096 else { return nil }
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard width * height <= 1_048_576 else { return nil }
        let pixel = Tokens.Separator.hairlineWidth(displayScale: scale)
        let edgeRows = Int(ceil(GlassOptics.rimDepth * scale)) + 1
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            // 横向胶囊中间的大块透明区域无需逐像素计算法线；仅两端圆弧和上下光带需要求值。
            if Task.isCancelled { return nil }
            let end = min(width / 2, (height + 1) / 2)
            let skipMiddle = width > height && y >= edgeRows && y < height - edgeRows
            let count = skipMiddle ? 2 * end : width
            for i in 0..<count {
                let x = skipMiddle && i >= end ? width - count + i : i
                let point = CGPoint(x: (CGFloat(x) + 0.5) * pixel, y: (CGFloat(y) + 0.5) * pixel)
                let s = sample(point, in: size)
                guard s.distance >= 0, s.distance < GlassOptics.rimDepth else { continue }
                let color = s.rimColor(pixel: pixel, dark: dark, increased: increased)
                let alpha = UInt8(clamping: Int((255 * color.alpha).rounded()))
                let index = 4 * (y * width + x)
                if color.white {
                    bytes[index] = alpha
                    bytes[index + 1] = alpha
                    bytes[index + 2] = alpha
                }
                bytes[index + 3] = alpha
            }
        }
        guard let data = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// 单个表面的串行后台执行器。只缓存最近一组几何数据，不缓存源图、页面或跨会话的 CI 中间结果。
actor GlassFrameRenderer {
    private lazy var context = CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    private var geometry: (size: CGSize, map: CIImage, mask: CIImage)?
    private var units: CGVector?

    private func displace(_ input: CIImage, map: CIImage) -> CIImage {
        input.applyingFilter("CIDisplacementDistortion", parameters: [
            "inputDisplacementImage": map, kCIInputScaleKey: 16.0
        ])
    }

    /// RG 是数值，不是照片。禁用色彩转换并保留浮点 0.5，避免 8 位的 127/128 带来中心漂移。
    private func vectorImage(_ values: [Float], size: CGSize) -> CIImage {
        let data = values.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: Int(size.width) * 2 * MemoryLayout<Float>.size,
                       size: size, format: .RGf, colorSpace: nil)
    }

    /// 用已知坐标网格实测当前 CI 后端的符号与每单位 RG 对应的像素数。校准不通过就不展示位移图。
    private func calibrate() -> CGVector? {
        let size = CGSize(width: 32, height: 32)
        var grid: [Float] = []
        for y in 0..<32 {
            for x in 0..<32 { grid += [Float(x) / 32, Float(y) / 32] }
        }
        let input = vectorImage(grid, size: size)
        func read(_ level: Float) -> CGPoint {
            let map = vectorImage(Array(repeating: level, count: grid.count), size: size)
            var pixel = [Float](repeating: 0, count: 4)
            pixel.withUnsafeMutableBytes { bytes in
                guard let address = bytes.baseAddress else { return }
                context.render(displace(input, map: map), toBitmap: address, rowBytes: 16,
                               bounds: CGRect(x: 16, y: 16, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            }
            return CGPoint(x: CGFloat(pixel[0]) * 32, y: CGFloat(pixel[1]) * 32)
        }
        let zero = read(0.5), shifted = read(0.75)
        let result = CGVector(dx: (shifted.x - zero.x) * 4, dy: (shifted.y - zero.y) * 4)
        guard abs(zero.x - 16) < 0.1, abs(zero.y - 16) < 0.1,
              abs(result.dx) >= 6, abs(result.dy) >= 6,
              let xRange = Self.safeRange(unit: result.dx),
              let yRange = Self.safeRange(unit: result.dy),
              xRange.contains(-GlassOptics.maximumOffset), xRange.contains(GlassOptics.maximumOffset),
              yRange.contains(-GlassOptics.maximumOffset), yRange.contains(GlassOptics.maximumOffset) else { return nil }
        return result
    }

    /// RG 通道只能表示 [0,1]。先用实测校准单位推导安全范围，不能把越界位移夹成另一种折射。
    private static func safeRange(unit: CGFloat) -> ClosedRange<CGFloat>? {
        guard unit.isFinite, abs(unit) > 0.0001 else { return nil }
        let low = min(0.5 - GlassOptics.maximumOffset / unit, 0.5 + GlassOptics.maximumOffset / unit)
        let high = max(0.5 - GlassOptics.maximumOffset / unit, 0.5 + GlassOptics.maximumOffset / unit)
        return low >= 0 && high <= 1 ? low...high : nil
    }

    private func maps(size: CGSize) -> (map: CIImage, mask: CIImage)? {
        if let geometry, geometry.size == size { return (geometry.map, geometry.mask) }
        if units == nil { units = calibrate() }
        guard let units,
              let xRange = Self.safeRange(unit: units.dx), let yRange = Self.safeRange(unit: units.dy) else { return nil }
        let width = Int(size.width), height = Int(size.height)
        var rg = [Float](repeating: 0.5, count: width * height * 2)
        var alpha = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // CI 的第一行在底部，UIKit 的第一行在顶部；位置和位移的 y 都需要翻转一次。
                let p = CGPoint(x: CGFloat(x) + 0.5, y: size.height - CGFloat(y) - 0.5)
                let s = GlassOptics.sample(p, in: size)
                guard s.distance >= 0, s.t < 1 else { continue }
                let i = y * width + x
                let x = 0.5 + s.offset.dx / units.dx
                let y = 0.5 - s.offset.dy / units.dy
                guard xRange.contains(x), yRange.contains(y) else { return nil }
                rg[2 * i] = Float(x)
                rg[2 * i + 1] = Float(y)
                // 外半带用不透明的处理图替换系统材质，内半带才向实时材质羽化。
                alpha[i] = UInt8((255 * min(1, 2 * (1 - s.t))).rounded())
            }
        }
        let map = vectorImage(rg, size: size)
        let mask = CIImage(bitmapData: Data(alpha), bytesPerRow: width, size: size, format: .A8, colorSpace: nil)
        geometry = (size, map, mask)
        return (map, mask)
    }

    func render(_ snapshot: GlassSnapshot, canvas: ThemeColorSpec, dark: Bool, displacePixels: Bool) -> CGImage? {
        let rect = snapshot.rect
        let size = CGSize(width: ceil(rect.width), height: ceil(rect.height))
        guard !Task.isCancelled, size.width > 0, size.height > 0, max(size.width, size.height) <= 1024,
              let maps = maps(size: size) else { return nil }
        let input = CIImage(cgImage: snapshot.image)
        let background = CIColor(red: CGFloat(canvas.red), green: CGFloat(canvas.green), blue: CGFloat(canvas.blue))
        let opaque = input.composited(over: CIImage(color: background)).cropped(to: input.extent)
        let blurred = opaque.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: GlassOptics.blurRadiusPixels])
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: rect.maxY - input.extent.height))
        let bounds = CGRect(origin: .zero, size: size)
        let bent = displacePixels ? displace(blurred.cropped(to: bounds), map: maps.map) : blurred
        // 主题画布压低高频文字，避免滚动时读到第二份列表。开关位移时不改变模糊、着墨和遮罩。
        let wash = CIColor(red: CGFloat(canvas.red), green: CGFloat(canvas.green), blue: CGFloat(canvas.blue),
                           alpha: dark ? 0.42 : 0.34)
        let band = CIImage(color: wash).composited(over: bent).applyingFilter("CISourceInCompositing", parameters: [
            kCIInputBackgroundImageKey: maps.mask
        ])
        guard !Task.isCancelled else { return nil }
        return context.createCGImage(band, from: bounds)
    }
}

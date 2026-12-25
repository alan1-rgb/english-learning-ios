import CoreImage
import Foundation

/// 图片是不可变的；rect 使用 UIKit 左上角原点，已经减掉局部截图的起点，单位为像素（1px/pt）。
struct GlassSnapshot: @unchecked Sendable {
    let image: CGImage
    let rect: CGRect
}

enum GlassOptics {
    static let band: CGFloat = 8
    static let amplitude: CGFloat = 2.5

    struct Sample {
        let normal: CGVector
        let distance: CGFloat

        var t: CGFloat { min(1, max(0, distance / band)) }

        /// 注意这里求的是“去哪里取颜色”，不是把原像素推向哪里。往内取色，特征就向外移动。
        var offset: CGVector {
            let shift = -amplitude * 4 * t * (1 - t)
            return CGVector(dx: shift * normal.dx, dy: shift * normal.dy)
        }

        var reflection: CGFloat {
            // 圆弧的掠射角越大反射越强；左上受光，背光侧仍保留独立于背景的环境反射。
            let cosine = sqrt(max(0, 1 - (1 - t) * (1 - t)))
            let fresnel = 0.04 + 0.96 * pow(1 - cosine, 5)
            let light = max(0, -0.6 * normal.dx - 0.8 * normal.dy)
            return (0.25 + 0.75 * light) * (0.55 + 0.45 * fresnel)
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

    /// 按物理屏幕像素制作透明轮廓，不依赖采样纹理。使用预乘 alpha，保证 source-over 合成正确。
    static func rim(size: CGSize, scale: CGFloat, dark: Bool, increased: Bool) -> CGImage? {
        guard size.width > 0, size.height > 0, scale >= 1,
              max(size.width, size.height) * scale <= 4096 else { return nil }
        let width = Int(ceil(size.width * scale)), height = Int(ceil(size.height * scale))
        guard width * height <= 1_048_576 else { return nil }
        let pixel = Tokens.Separator.hairlineWidth(displayScale: scale)
        let floorAlpha: CGFloat = increased ? 0.27 : 0.16
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            // 横向胶囊中间的大块透明区域无需逐像素计算法线；仅两端圆弧和上下光带需要求值。
            if Task.isCancelled { return nil }
            let end = min(width / 2, (height + 1) / 2)
            let skipMiddle = width > height && y >= 4 && y < height - 5
            let count = skipMiddle ? 2 * end : width
            for i in 0..<count {
                let x = skipMiddle && i >= end ? width - count + i : i
                // 在像素中心求值，相当于把 1px 线的中心向内挪半个线宽；内侧再留极窄的抗锯齿柔带。
                let point = CGPoint(x: (CGFloat(x) + 0.5) * pixel, y: (CGFloat(y) + 0.5) * pixel)
                let s = sample(point, in: size)
                let d = s.distance / pixel
                guard d >= 0, d < 4 else { continue }
                let shade = !dark && 0.6 * s.normal.dx + 0.8 * s.normal.dy > 0
                let strength = shade ? (increased ? 0.36 : 0.20) : floorAlpha + 0.44 * s.reflection
                let fade = max(0, d - 1)
                let alpha = UInt8((255 * strength * exp(-1.35 * fade) * min(1, 4 - d)).rounded())
                let index = 4 * (y * width + x)
                if !shade {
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
              abs(result.dx) >= 6, abs(result.dy) >= 6 else { return nil }
        return result
    }

    private func maps(size: CGSize) -> (map: CIImage, mask: CIImage)? {
        if let geometry, geometry.size == size { return (geometry.map, geometry.mask) }
        if units == nil { units = calibrate() }
        guard let units else { return nil }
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
                rg[2 * i] = Float(0.5 + s.offset.dx / units.dx)
                rg[2 * i + 1] = Float(0.5 - s.offset.dy / units.dy)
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
        let blurred = opaque.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 2.2])
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: rect.maxY - input.extent.height))
        let bounds = CGRect(origin: .zero, size: size)
        let bent = displacePixels ? displace(blurred.cropped(to: bounds), map: maps.map) : blurred
        // 主题画布压低高频文字，避免滚动时读到第二份列表。开关位移时不改变模糊、着墨和遮罩。
        let wash = CIColor(red: CGFloat(canvas.red), green: CGFloat(canvas.green), blue: CGFloat(canvas.blue),
                           alpha: dark ? 0.58 : 0.46)
        let band = CIImage(color: wash).composited(over: bent).applyingFilter("CISourceInCompositing", parameters: [
            kCIInputBackgroundImageKey: maps.mask
        ])
        guard !Task.isCancelled else { return nil }
        return context.createCGImage(band, from: bounds)
    }
}

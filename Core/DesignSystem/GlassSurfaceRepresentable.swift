import SwiftUI

/// 在真机通过采样隔离和耗时验收前，默认仅开启实时系统材质与静态边光。
/// DEBUG 启动参数用于同机 A/B；不持久化，也不能绕过原生玻璃与无障碍门控。
enum GlassExperiment {
    static let legacy = flag("-G1Legacy")
    static var sampling: Bool {
        shouldSample(debugForce: debugSampleFlag, releaseDefault: releaseSamplingEnabled,
                     arguments: ProcessInfo.processInfo.arguments)
    }
    // 单独保留准入位。后续专门的 Release 提交只翻转这一项，停采样参数始终可用。
    static let releaseSamplingEnabled = false
    static let debugSampleFlag = flag("-G1Sample")
    static let displacement = !flag("-G1NoDisplacement")
    static let highlights = !flag("-G1NoRim")
    // 原生交互变形由系统控制，保留单独关闭附加光层的入口，便于排查双轮廓。
    static let nativeRim = !ProcessInfo.processInfo.arguments.contains("-G1NoNativeRim")

    /// DEBUG 默认静态，内部包可用 -G1Sample 做 A/B；Release 是否采样由独立准入位控制。
    /// -G1NoSampling 在两种构建中都优先停采，避免把 DEBUG 强制开关带入正式构建。
    static func shouldSample(debugForce: Bool, releaseDefault: Bool, arguments: [String]) -> Bool {
        guard !arguments.contains("-G1NoSampling") else { return false }
        #if DEBUG
        return debugForce
        #else
        return releaseDefault
        #endif
    }

    private static func flag(_ name: String) -> Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(name)
        #else
        return false
        #endif
    }
}

/// 把 SwiftUI 环境压成可比较的值。比如只改变 Tab 图标弹跳时，配置不变，就不需要重建背景。
struct GlassSurfaceConfiguration: Equatable {
    let canvas: ThemeColorSpec
    let dark: Bool
    let scale: CGFloat
    let increased: Bool
    let tintAlpha: Double
    let sampling: Bool
    let displacement: Bool
    let highlights: Bool
}

struct GlassSurfaceRepresentable: UIViewRepresentable {
    let tintAlpha: Double
    @Environment(\.glassBackdrop) private var backdrop
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> GlassSurfaceView {
        GlassSurfaceView(frame: .zero)
    }

    func updateUIView(_ uiView: GlassSurfaceView, context: Context) {
        let configuration = GlassSurfaceConfiguration(
            canvas: palette.background, dark: scheme == .dark, scale: scale,
            increased: contrast == .increased, tintAlpha: tintAlpha,
            sampling: GlassExperiment.sampling && !reduceTransparency && !reduceMotion,
            displacement: GlassExperiment.displacement, highlights: GlassExperiment.highlights
        )
        uiView.configure(configuration, source: configuration.sampling ? backdrop : nil)
    }

    static func dismantleUIView(_ uiView: GlassSurfaceView, coordinator: ()) {
        // 键盘、阅读页、登出或降低透明度都会移除这个背景，不等待下一次布局才释放观察者。
        uiView.disconnect()
    }
}

/// 仅原生档需要 SwiftUI 桥。兼容档直接挂同一个 UIKit 光层，避免多次合成。
struct GlassRimRepresentable: UIViewRepresentable {
    let dark: Bool
    let scale: CGFloat
    let increased: Bool

    func makeUIView(context: Context) -> GlassRimView { GlassRimView(frame: .zero) }

    func updateUIView(_ view: GlassRimView, context: Context) {
        view.configure(scale: scale, dark: dark, increased: increased)
    }

    static func dismantleUIView(_ view: GlassRimView, coordinator: ()) { view.clear() }
}

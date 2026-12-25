import SwiftUI

/// 在真机通过采样隔离和耗时验收前，默认仅开启实时系统材质与静态边光。
/// DEBUG 启动参数用于同机 A/B；不持久化，也不能绕过原生玻璃与无障碍门控。
enum GlassExperiment {
    static let legacy = flag("-G1Legacy")
    static let sampling = flag("-G1Sample")
    static let displacement = !flag("-G1NoDisplacement")
    static let highlights = !flag("-G1NoRim")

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

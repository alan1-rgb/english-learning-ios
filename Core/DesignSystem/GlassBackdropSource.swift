import AVFoundation
import SwiftUI
import UIKit
import WebKit

private struct GlassBackdropKey: EnvironmentKey {
    // EnvironmentValues 可能在非主 actor 上被构造；默认值只读且可安全跨 actor 传递。
    static let defaultValue = GlassBackdropSource.noSource
}

extension EnvironmentValues {
    var glassBackdrop: GlassBackdropSource? {
        get { self[GlassBackdropKey.self] }
        set { self[GlassBackdropKey.self] = newValue }
    }
}

/// 每个 RootTabLayout 独享一份。只借用安全区桥接已经找到的控制器，
/// 不接管导航代理，也不强持有页面、底栏或任何业务像素。
@MainActor
final class GlassBackdropSource {
    private weak var container: UIViewController?
    private weak var content: UIView?
    weak var surface: GlassSurfaceView?
    private var page: [ObjectIdentifier] = []
    private weak var transition: UIViewControllerTransitionCoordinator?

    nonisolated init() {}

    nonisolated static var noSource: GlassBackdropSource? { nil }

    func update(host: UIViewController, candidates: [UIViewController], window: UIWindow) {
        // 先排除宿主、模态和不可见分支。两个可见容器并存时宁可漏采也不凭层级猜测。
        let visible = candidates.filter { candidate in
            guard (candidate is UITabBarController || candidate is UINavigationController),
                  candidate !== host, candidate !== window.rootViewController,
                  let view = candidate.viewIfLoaded, view !== host.viewIfLoaded,
                  view.window === window, Self.isVisible(view),
                  view.convert(view.bounds, to: window).intersects(window.bounds) else { return false }
            var parent = candidate.parent
            while let current = parent {
                if current === host { return true }
                parent = current.parent
            }
            return false
        }
        guard visible.count == 1, let target = visible.first, let view = target.viewIfLoaded else {
            reset()
            return
        }
        let newPage = Self.visibleControllers(target).map(ObjectIdentifier.init)
        guard container !== target || content !== view || page != newPage else { return }
        container = target
        content = view
        page = newPage
        invalidateContent()
    }

    func reset() {
        // 安全区桥每次布局都会复查。重复的空状态不应反复递增代次或清理同一张空图。
        guard container != nil || content != nil || !page.isEmpty else { return }
        container = nil
        content = nil
        page = []
        transition = nil
        surface?.stopSampling()
    }

    /// 切 Tab（即使复用同一个 UITabBarController）、页面刷新时，先撤旧图，再合并到下一轮主队列。
    func invalidateContent() {
        surface?.invalidateBackdrop()
    }

    private static func isVisible(_ view: UIView) -> Bool {
        var node: UIView? = view
        while let current = node {
            if current.isHidden || current.alpha < 0.99 { return false }
            node = current.superview
        }
        return true
    }

    private static func visibleControllers(_ root: UIViewController) -> [UIViewController] {
        // Tab 和导航栈会保留离屏页；只沿公开的选中页、栈顶页和已挂载 children 继续找。
        let children: [UIViewController]
        if let tabs = root as? UITabBarController {
            children = [tabs.selectedViewController].compactMap { $0 }
        } else if let navigation = root as? UINavigationController {
            children = [navigation.topViewController].compactMap { $0 }
        } else {
            children = root.children.filter { $0.viewIfLoaded?.window != nil }
        }
        return [root] + children.flatMap { visibleControllers($0) }
    }

    /// 每次读取和提交都重新确认归属，防止转场中出现旧页贴到新页、或底栏递归采到自己。
    func region(for bar: UIView) -> (view: UIView, rect: CGRect)? {
        guard let window = bar.window, let container, let content,
              container.viewIfLoaded === content, content.window === window,
              content !== window, !bar.isDescendant(of: content), !content.isDescendant(of: bar),
              Self.isVisible(bar), Self.isVisible(content), container.parent != nil,
              window.rootViewController?.presentedViewController == nil else { return nil }
        let controllers = Self.visibleControllers(container)
        guard !controllers.contains(where: { $0.presentedViewController != nil }) else { return nil }
        if let coordinator = controllers.compactMap({ $0.transitionCoordinator }).first {
            // 不轮询转场。无论完成还是手势取消，都只在 UIKit 给出最终布局后重采一次。
            if transition !== coordinator {
                transition = coordinator
                coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                    self?.transition = nil
                    self?.invalidateContent()
                }
            }
            return nil
        }
        let rect = bar.convert(bar.bounds, to: content)
        guard rect.width.isFinite, rect.height.isFinite, rect.minX.isFinite, rect.minY.isFinite,
              rect.width > 0, rect.height > 0, rect.size == bar.bounds.size,
              content.bounds.contains(rect), window.bounds.contains(bar.convert(bar.bounds, to: window)) else { return nil }
        return (content, rect)
    }

    /// 仅在确定的源内查找穿过边带的滚动容器。特殊渲染层可能在 drawHierarchy 中变成黑洞，
    /// 必须靠类型拒绝，不能按亮度拒绝（OLED 上真正的黑色恰好也是零亮度）。
    static func scrollViews(in view: UIView, intersecting rect: CGRect) -> [UIScrollView]? {
        var result: [UIScrollView] = []
        func visit(_ node: UIView) -> Bool {
            if node.isHidden || node.alpha == 0 { return true }
            let overlaps = node.convert(node.bounds, to: view).intersects(rect)
            if !overlaps && node.clipsToBounds { return true }
            if overlaps {
                if node is WKWebView || node.layer is CAMetalLayer || node.layer is AVPlayerLayer ||
                    (node as? UITextField)?.isSecureTextEntry == true { return false }
                if let scroll = node as? UIScrollView, scroll.isScrollEnabled {
                    result.append(scroll)
                }
            }
            return node.subviews.allSatisfy { visit($0) }
        }
        return visit(view) ? result : nil
    }

    static func capture(view: UIView, rect: CGRect) -> GlassSnapshot? {
        // 最大 3.5pt 位移 + 1.8px 模糊的约三倍半径，10pt 外扩给位移和滤镜留足边界。源边界不足时 Core Image 才复制最外像素。
        let region = rect.insetBy(dx: -10, dy: -10).integral.intersection(view.bounds)
        guard !(view is UIWindow), !rect.isEmpty, view.bounds.contains(rect),
              region.width > 0, region.height > 0, max(region.width, region.height) <= 1024 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        var drawn = false
        let image = UIGraphicsImageRenderer(size: region.size, format: format).image { renderer in
            // 只移动原点，不改变源视图的比例；渲染器自己的小画布负责裁剪。
            renderer.cgContext.translateBy(x: -region.minX, y: -region.minY)
            drawn = view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
        }
        guard drawn, let pixels = image.cgImage, hasCoverage(pixels) else { return nil }
        return GlassSnapshot(image: pixels, rect: rect.offsetBy(dx: -region.minX, dy: -region.minY))
    }

    private static func hasCoverage(_ image: CGImage) -> Bool {
        // 在合成主题画布前检查 alpha，透明空帧与纯黑实帧从这里起分道扬镳。
        var alpha = [UInt8](repeating: 0, count: image.width * image.height)
        return alpha.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return bytes.contains { $0 != 0 }
        }
    }
}

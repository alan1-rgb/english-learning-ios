import SwiftUI
import UIKit

extension View {
    /// 为目标控件声明无障碍标识符；在 Debug 构筑下额外叠加一个不拦截手势的透明 UIView 锚点，
    /// 供模拟器 XCTest 通过 UIKit 视图树直接读取该控件布局完成后的真实屏幕坐标。
    /// 说明：SwiftUI 的无障碍节点是按需懒创建的，普通 XCTest 无法稳定通过无障碍树拿到坐标，
    /// 使用 background 锚点可以精确跟随控件最终 frame，且不会影响排版或触摸事件。
    func uiLayoutMeasured(_ identifier: String) -> some View {
        accessibilityIdentifier(identifier)
            .uiLayoutProbe(identifier)
    }

    /// 仅测量内部布局时不要给整组子控件覆盖无障碍标识符，尤其是底栏中的五个按钮。
    func uiLayoutProbe(_ identifier: String) -> some View {
        background {
            #if DEBUG
            UILayoutMeasurementAnchor(identifier: identifier)
                .allowsHitTesting(false)
            #endif
        }
    }
}

#if DEBUG
/// 仅在 Debug 下编译的透明测量视图：统一以 `ui.measure.` 作为前缀，方便测试精确查找。
private struct UILayoutMeasurementAnchor: UIViewRepresentable {
    let identifier: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = "ui.measure.\(identifier)"
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // 视图复用或状态切换时同步更新标识符，防止读到旧控件坐标。
        uiView.accessibilityIdentifier = "ui.measure.\(identifier)"
    }
}
#endif

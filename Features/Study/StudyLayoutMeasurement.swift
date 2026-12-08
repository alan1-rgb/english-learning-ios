import SwiftUI
import UIKit

extension View {
    /// 标识正式控件；Debug 构建额外放一个透明测量点，供真实宿主测试读取布局后的坐标。
    /// SwiftUI 的辅助功能节点是按需生成的，普通 XCTest 不能把“没有节点”当作“没有控件”。
    /// background 接受控件已算好的尺寸，不参与正文排版，也不接收点击或滑动。
    func studyMeasured(_ identifier: String) -> some View {
        accessibilityIdentifier(identifier)
            .background {
                #if DEBUG
                StudyMeasurementAnchor(identifier: identifier).allowsHitTesting(false)
                #endif
            }
    }
}

#if DEBUG
private struct StudyMeasurementAnchor: UIViewRepresentable {
    let identifier: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = "study.measure.\(identifier)"
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { }
}
#endif

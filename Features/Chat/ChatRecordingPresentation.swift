import SwiftUI

/// 页面把正在录音的模型交给共同根层绘制。只传同一个对象，不搬动接收长按的 UIKit 按钮。
/// 比较对象身份即可判断是否更换会话；音量和转写更新由浮层直接观察模型。
struct ChatRecordingOverlaySource: Equatable {
    let model: ChatVoiceInputModel

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.model === rhs.model }
}

struct ChatRecordingOverlaySourceKey: PreferenceKey {
    static var defaultValue: ChatRecordingOverlaySource? = nil

    static func reduce(value: inout ChatRecordingOverlaySource?, nextValue: () -> ChatRecordingOverlaySource?) {
        if let next = nextValue() { value = next }
    }
}

/// 录音输入按钮向根层上报的全局坐标系 `CGRect` 锚点：
/// 用于让根层 `ChatRecordingOverlay` 将呼吸光晕圆与悬浮锁头胶囊对齐在按钮正上方，
/// 同时严格保证按钮本身的 UIKit 控件实例、尺寸和圆角零重建零位移。
struct ChatRecordingAnchorFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isEmpty {
            value = next
        }
    }
}

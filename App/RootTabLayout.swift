import SwiftUI
import UIKit

/// 根布局把页面和底栏作为上下两个兄弟视图：底栏先占据真实高度，TabView 只获得剩余空间。
/// 这样 NavigationStack 内的页面无需知道底栏尺寸，也不会把底部按钮画到底栏后面。
struct RootTabLayout<Content: View, Bar: View>: View {
    let content: Content
    let bar: Bar
    @State private var keyboardVisible = false

    init(@ViewBuilder content: () -> Content, @ViewBuilder bar: () -> Bar) {
        self.content = content()
        self.bar = bar()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 软件键盘出现时移除底栏及其占位，避免底栏随可用区域缩小而升到键盘上方。
            // 页面仍遵守系统键盘安全区，所以聊天输入栏直接贴住键盘，不需要手算键盘高度。
            if !keyboardVisible {
                bar
                    // 立即移除栏本身，避免默认淡出期间仍能看到它随键盘向上移动。
                    // 下方的键盘动画只负责页面可用高度变化，Tab 选中胶囊仍使用原来的滑动动画。
                    .transition(.identity)
            }
        }
        // 只有背景延伸至 Home 指示条；按钮和页面内容仍留在容器安全区内。
        .background(Tokens.Colors.background.ignoresSafeArea(.container, edges: .bottom))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
            guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            // 本应用只支持单窗口、竖屏 iPhone。通知中的矩形使用屏幕坐标，必须与屏幕范围比较；
            // 不能与已被键盘缩短的页面范围比较，否则键盘恰好贴边时会被误判为隐藏。
            updateKeyboard(RootKeyboardVisibility.isVisible(frame: frame, screen: UIScreen.main.bounds), notification: notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { notification in
            updateKeyboard(false, notification: notification)
        }
    }

    private func updateKeyboard(_ visible: Bool, notification: Notification) {
        guard keyboardVisible != visible else { return }
        // 使用系统通知给出的时长同步腾出/恢复底栏空间；不把这个动画绑定到 Tab 选择状态。
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
        withAnimation(.easeOut(duration: duration)) {
            keyboardVisible = visible
        }
    }
}

/// 判断键盘是否实际进入屏幕：外接键盘可能发送零高度或屏幕外的矩形，不能仅凭通知隐藏底栏。
enum RootKeyboardVisibility {
    static func isVisible(frame: CGRect, screen: CGRect) -> Bool {
        let overlap = screen.intersection(frame)
        return !overlap.isNull && overlap.width > 0 && overlap.height > 0
    }
}

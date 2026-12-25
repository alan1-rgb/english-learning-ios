import SwiftUI
import UIKit

/// 根布局采用悬浮安全区插槽（`.safeAreaInset(edge: .bottom, spacing: 0)`）承载底栏与主内容：
/// 1. 滚动页面（`ScrollView` / `List`）内容可自然延伸并流经悬浮液态玻璃/毛玻璃底栏背后，呈现真实透底层次，
///    同时系统自动追加与底栏等高的底部 `contentInset`，滑到底部时末项完整停在胶囊上方不被遮挡；
/// 2. 自带底部输入栏或操作区的页面（如聊天输入栏、闪卡评分条、二级页页脚）自动遵守底栏注入的安全区，
///    精准对齐底栏上沿，不需要各业务页手写或硬编码底栏高度；
/// 3. 软件键盘弹出或课文阅读/听写页通过 `RootTabBarHiddenKey` 隐藏底栏时移除 `bar`，底部安全区增量立即归零。
struct RootTabLayout<Content: View, Bar: View>: View {
    let content: Content
    let bar: Bar
    /// 键盘通知中心：生产环境默认使用系统共享的 `.default`，
    /// 单元测试可通过重载构造器注入独立实例，避免把模拟键盘事件广播给宿主 App 窗口或受到外部通知干扰。
    private let notificationCenter: NotificationCenter
    @State private var keyboardVisible = false
    @State private var pageHidesBar = false
    /// 延迟恢复底栏的任务：在课文页 push 听写页的转场帧里，前页 `onDisappear` 与新页 `onAppear` 可能短暂错开，
    /// 如果瞬间把底栏恢复又立刻隐藏，会触发整棵根容器尺寸与 Environment 震荡；
    /// 延迟 50ms 确认无新页面请求隐藏后再恢复显示，既消除转场抖动，又保证正常返回目录时无感知恢复底栏。
    @State private var restoreBarTask: Task<Void, Never>?

    init(@ViewBuilder content: () -> Content, @ViewBuilder bar: () -> Bar) {
        self.notificationCenter = .default
        self.content = content()
        self.bar = bar()
    }

    /// 带自定义通知中心的构造器：保持原有两参数调用点零改动，同时让布局测试可以完全隔离键盘通知。
    init(
        notificationCenter: NotificationCenter,
        @ViewBuilder content: () -> Content,
        @ViewBuilder bar: () -> Bar
    ) {
        self.notificationCenter = notificationCenter
        self.content = content()
        self.bar = bar()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 软件键盘出现时移除底栏并归零底部 inset，避免底栏随可用区域缩小而升到键盘上方。
            // 页面仍遵守系统键盘安全区，所以聊天输入栏直接贴住键盘，不会与底栏高度双重叠加。
            // 阅读页/听写页通过偏好向根层申请隐藏；移除整个栏而非设为透明，正文才能获得释放的完整视口。
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !keyboardVisible && !pageHidesBar {
                    bar
                        // 立即移除栏本身，避免默认淡出期间仍能看到它随键盘向上移动。
                        // 下方的键盘动画只负责页面可用高度变化，Tab 选中胶囊仍使用原来的滑动动画。
                        .transition(.identity)
                }
            }
            // 只有底层画布背景延伸至 Home 指示条；页面内容与胶囊底栏仍遵守各自安全区边界。
            .background(Tokens.Colors.background.ignoresSafeArea(.container, edges: .bottom))
        .onPreferenceChange(RootTabBarHiddenKey.self) { hidden in
            if hidden {
                // 任意子页要求隐藏底栏时立即取消待执行的恢复任务，并幂等切为隐藏态。
                restoreBarTask?.cancel()
                restoreBarTask = nil
                if !pageHidesBar {
                    pageHidesBar = true
                }
            } else {
                // 请求恢复底栏时先做极短防抖：若同一转场内有新页面（例如从课文进入听写）立刻声明隐藏，
                // 该任务会被取消，从而彻底杜绝 `true -> false -> true` 的偏好震荡与根布局重算。
                guard pageHidesBar, restoreBarTask == nil else { return }
                restoreBarTask = Task { @MainActor in
                    do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
                    // 并发边界保护：如果 50ms 定时器刚到期、本任务尚未在主线程恢复执行时，
                    // 新页面已经触发了 `hidden == true` 并取消了本任务，此处必须立刻退出，
                    // 避免把已经被新页面锁定的 `pageHidesBar` 错误改回 false。
                    guard !Task.isCancelled else { return }
                    restoreBarTask = nil
                    if pageHidesBar {
                        pageHidesBar = false
                    }
                }
            }
        }
        .onDisappear {
            restoreBarTask?.cancel()
            restoreBarTask = nil
        }
        .onReceive(notificationCenter.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notification in
            guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            // 本应用只支持单窗口、竖屏 iPhone。通知中的矩形使用屏幕坐标，必须与屏幕范围比较；
            // 不能与已被键盘缩短的页面范围比较，否则键盘恰好贴边时会被误判为隐藏。
            updateKeyboard(RootKeyboardVisibility.isVisible(frame: frame, screen: UIScreen.main.bounds), notification: notification)
        }
        .onReceive(notificationCenter.publisher(for: UIResponder.keyboardWillHideNotification)) { notification in
            updateKeyboard(false, notification: notification)
        }
    }

    private func updateKeyboard(_ visible: Bool, notification: Notification) {
        guard keyboardVisible != visible else { return }
        // 使用系统通知给出的时长同步腾出/恢复底栏空间；不把这个动画绑定到 Tab 选择状态。
        let duration = (notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0
        if duration > 0 {
            withAnimation(.easeOut(duration: duration)) {
                keyboardVisible = visible
            }
        } else {
            // 当动画时长为 0（如系统无动画切换或测试模拟通知）时直接更新状态，
            // 避免创建无意义的零时长动画事务，让首帧布局提交更加直接稳定。
            keyboardVisible = visible
        }
    }
}

/// 仅可见的阅读页上报隐藏请求；返回目录后恢复默认 false，不把底栏状态存成全局开关。
/// 多个子视图同时报告时取“或”，避免普通页面的默认值覆盖阅读页的请求。
struct RootTabBarHiddenKey: PreferenceKey {
    static var defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

/// NavigationStack 会缓存已进入的页面，所以用出现/消失状态限制请求的有效期。
/// 这样从首页、历史或搜索打开课文都能复用同一规则，返回后也不会残留隐藏状态。
struct LessonHidesRootTabBar: ViewModifier {
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .preference(key: RootTabBarHiddenKey.self, value: isVisible)
            .onAppear {
                if !isVisible { isVisible = true }
            }
            .onDisappear {
                if isVisible { isVisible = false }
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

import SwiftUI
import UIKit

/// 根布局采用「全屏透底内容 + 悬浮底栏 + 跨 UIKit/SwiftUI 安全区同步」架构：
/// 1. 滚动页面（`ScrollView` / `List`）保持完整全屏 frame，内容可自然延伸并流经悬浮液态玻璃/毛玻璃底栏背后，
///    同时通过向顶层 UIKit 容器（`UITabBarController` / `UINavigationController`）同步写入
///    `additionalSafeAreaInsets.bottom`，让系统自动追加与底栏等高的底部 `contentInset`，滑到底部时末项不被遮挡；
///    （说明：在 iOS 16–18 上，SwiftUI 外层 `.safeAreaInset` 会被 `TabView`/`NavigationStack` 底层 UIKit 容器吞掉，
///    因此必须通过公开的 `UIViewController.additionalSafeAreaInsets` 把底栏占高透传进 UIKit 导航与标签容器，
///    纯 SwiftUI 内容则由外层 `.safeAreaInset` 兜底，两套机制互斥，避免双重叠加。）
/// 2. 自带底部输入栏或操作区的页面（如聊天输入栏、闪卡评分条、二级页页脚、页面内 `.safeAreaInset`）
///    自动遵守注入的底部安全区，精准对齐底栏上沿，不需要各业务页手写或硬编码底栏高度；
/// 3. 软件键盘弹出或课文阅读/听写页通过 `RootTabBarHiddenKey` 隐藏底栏时移除 `bar`，
///    同时将额外底部安全区增量立刻归零，确保键盘安全区与底栏高度绝不双重叠加。
struct RootTabLayout<Content: View, Bar: View>: View {
    @Environment(\.appPalette) private var palette
    let content: Content
    let bar: Bar
    /// 键盘通知中心：生产环境默认使用系统共享的 `.default`，
    /// 单元测试可通过重载构造器注入独立实例，避免把模拟键盘事件广播给宿主 App 窗口或受到外部通知干扰。
    private let notificationCenter: NotificationCenter
    // 状态由根布局持有，不能设成全局单例：退出登录后下一个账号必须拿到一个全新的源。
    @State private var backdrop = GlassBackdropSource()
    @State private var keyboardVisible = false
    @State private var pageHidesBar = false
    /// 延迟恢复底栏的任务：在课文页 push 听写页的转场帧里，前页 `onDisappear` 与新页 `onAppear` 可能短暂错开，
    /// 如果瞬间把底栏恢复又立刻隐藏，会触发整棵根容器尺寸与 Environment 震荡；
    /// 延迟 50ms 确认无新页面请求隐藏后再恢复显示，既消除转场抖动，又保证正常返回目录时无感知恢复底栏。
    @State private var restoreBarTask: Task<Void, Never>?
    /// 实时测得的底栏本体高度（单位 pt）：
    /// - 支持常规 73pt 悬浮底栏、测试夹具自定义高度（如 58pt / 62pt）以及 Dynamic Type 辅助大字号自动撑高；
    /// - 底栏因键盘或阅读页暂时隐藏时保留最近测量值，恢复显示首帧即可零延迟同步底部安全区。
    @State private var measuredBarHeight: CGFloat = 0
    /// 标记当前 `content` 子树中是否已由 UIKit 容器桥接接管底部安全区：
    /// - `true`：由 `RootTabSafeAreaInsetBridge` 写入顶层 `UITabBarController`/`UINavigationController` 的
    ///   `additionalSafeAreaInsets.bottom`，外层不再重复叠加 `.safeAreaInset`；
    /// - `false`：说明 `content` 是纯 SwiftUI 视图，无 UIKit 导航/标签容器，改由外层 `.safeAreaInset` 提供等价避让。
    @State private var usesUIKitSafeAreaBridge = false

    /// 当前是否应当展示底部栏。
    private var showsBar: Bool {
        !keyboardVisible && !pageHidesBar
    }

    /// 当前应当注入给内容区的有效底部避让高度：底栏展示时取实测高度，隐藏时立刻归零。
    private var activeBarInset: CGFloat {
        showsBar ? measuredBarHeight : 0
    }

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
        ZStack(alignment: .bottom) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 把当前生效的底栏高度通过 Environment 透传给挂在 UIKit 容器外侧的根层浮层（例如 AppUndoToastHost）。
                .environment(\.rootTabBarBottomInset, activeBarInset)
                // 仅当 content 不含 UIKit 导航/标签容器时，用不可点击的透明安全区插槽提供避让，
                // 避免与下方 UIKit 容器桥接同时生效导致底部安全区重复叠加。
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !usesUIKitSafeAreaBridge && activeBarInset > 0 {
                        Color.clear
                            .frame(height: activeBarInset)
                            .allowsHitTesting(false)
                    }
                }
                // 放在 .background 中的透明 UIKit 桥接视图不会改变布局尺寸、不拦截触摸，
                // 也不会打断 SwiftUI PreferenceKey（如 RootTabBarHiddenKey）向上冒泡。
                .background {
                    RootTabSafeAreaInsetBridge(
                        bottomInset: activeBarInset,
                        backdrop: backdrop,
                        onBridgeStatusChange: { hasUIKitContainer in
                            if usesUIKitSafeAreaBridge != hasUIKitContainer {
                                usesUIKitSafeAreaBridge = hasUIKitContainer
                            }
                        }
                    )
                }

            // 软件键盘出现或阅读/听写页隐藏底栏时移除 bar 本身并立刻归零 activeBarInset：
            // 页面继续遵守系统键盘安全区，聊天输入栏与阅读页播放器直接贴住可用区下沿，不会与底栏高度双重叠加。
            if showsBar {
                // 必须在根可用区读取系统底距：胶囊自身的局部坐标看不到屏幕底部的安全区。
                // GeometryReader 占满可用区，而高度探针只包住 bar，绝不能把整屏高度写入 inset。
                GeometryReader { root in
                    bar
                        // 只允许栏读取源；页面、Toast 和录音浮层均不在这条环境分支内。
                        .environment(\.glassBackdrop, backdrop)
                        .environment(\.rootTabSafeBottom, root.safeAreaInsets.bottom)
                        .background {
                            // 在不影响 bar 自身布局尺寸的前提下实时读取底栏高度（含大字号动态撑高）。
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: RootTabBarHeightKey.self,
                                    value: proxy.size.height
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
                // 移除的是整个底栏分支，不能让包裹它的容器在键盘出现时继续淡出。
                .transition(.identity)
            }
        }
        // 画布延伸至屏幕底边，页面仍遵守系统安全区和实测的 Dock 避让高度。
        .background(palette.background.color.ignoresSafeArea(.container, edges: .bottom))
        .onPreferenceChange(RootTabBarHeightKey.self) { height in
            let normalized = max(0, height)
            // 仅当高度变化超过 0.25pt 时才写回状态，避免亚像素浮点抖动触发多余刷新。
            if abs(measuredBarHeight - normalized) > 0.25 {
                measuredBarHeight = normalized
            }
        }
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

/// 内部测量键：将悬浮底栏的实际渲染高度（含辅助大字号动态撑高）从 `bar` 槽位上报给 `RootTabLayout`。
private struct RootTabBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct RootTabSafeBottomKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

/// 根布局底栏占高环境键：供位于 UIKit 容器外侧的根层浮层（如 `AppUndoToastHost`）读取当前有效底栏高度。
private struct RootTabBarBottomInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// 仅供底栏判断向下还有多少空间。它不是页面需要避开的栏高，二者不能相加。
    var rootTabSafeBottom: CGFloat {
        get { self[RootTabSafeBottomKey.self] }
        set { self[RootTabSafeBottomKey.self] = newValue }
    }

    /// 根容器当前生效的悬浮底栏占高（单位 pt）：底栏显示时等于实测高度（常规 73pt），
    /// 键盘弹出或阅读页隐藏底栏时自动归零。
    var rootTabBarBottomInset: CGFloat {
        get { self[RootTabBarBottomInsetKey.self] }
        set { self[RootTabBarBottomInsetKey.self] = newValue }
    }
}

/// 透明的 UIKit 安全区桥接组件：
/// 在不引入额外 `UIHostingController`（从而不打断 SwiftUI `PreferenceKey` 与 `@Environment` 传播）的前提下，
/// 定位宿主控制器下方的顶层 UIKit 容器（`UITabBarController` 或 `UINavigationController`），
/// 通过公开 API `UIViewController.additionalSafeAreaInsets.bottom` 把悬浮底栏高度透传给所有子页面与滚动视图。
private struct RootTabSafeAreaInsetBridge: UIViewRepresentable {
    let bottomInset: CGFloat
    let backdrop: GlassBackdropSource
    let onBridgeStatusChange: (Bool) -> Void

    func makeUIView(context: Context) -> RootTabSafeAreaBridgeView {
        let view = RootTabSafeAreaBridgeView()
        view.backdrop = backdrop
        view.desiredBottomInset = bottomInset
        view.onBridgeStatusChange = onBridgeStatusChange
        return view
    }

    func updateUIView(_ uiView: RootTabSafeAreaBridgeView, context: Context) {
        uiView.backdrop = backdrop
        uiView.onBridgeStatusChange = onBridgeStatusChange
        uiView.updateDesiredBottomInset(bottomInset)
    }

    static func dismantleUIView(_ uiView: RootTabSafeAreaBridgeView, coordinator: ()) {
        // 视图卸载时（例如测试拆除窗口或用户退出登录），把曾修改过的控制器额外安全区归零，不留脏状态。
        uiView.resetAppliedInsets()
    }
}

/// 承载 UIKit 安全区同步逻辑的零侵入透明视图。
/// 刻意不设置 `isHidden = true`，确保系统在挂载与尺寸变化时正常触发 `didMoveToWindow` 与 `layoutSubviews`，
/// 同时关闭交互和无障碍曝光，做到视觉、触摸与 VoiceOver 完全透明。
private final class RootTabSafeAreaBridgeView: UIView {
    weak var backdrop: GlassBackdropSource?
    var desiredBottomInset: CGFloat = 0
    var onBridgeStatusChange: ((Bool) -> Void)?

    /// 弱引用记录由本桥接写入过 `additionalSafeAreaInsets.bottom` 的控制器，
    /// 避免强引用造成内存泄漏，并能在容器替换或卸载时精确清理旧值。
    private let trackedContainers = NSHashTable<UIViewController>.weakObjects()
    // 只记录桥接自己加的高度，不把系统安全区或其他功能的额外留白算入底栏贡献。
    private var tabBarContributions: [ObjectIdentifier: CGFloat] = [:]
    /// 记录最近一次上报给 SwiftUI 的桥接状态，避免重复异步回调触发无意义重绘。
    private var lastReportedBridgeStatus: Bool?
    /// 首帧挂载时若子控制器尚未完成 `addChild`，允许在主队列顺延补扫少量次数后自动收敛停止。
    private var remainingMountRetries = 0
    private var isRetryScheduled = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            // 新挂进窗口时重置补扫额度：SwiftUI 的 TabView/NavigationStack 可能在同帧稍晚完成 addChild。
            remainingMountRetries = 3
            applyInsetIfPossible()
        } else {
            resetAppliedInsets()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyInsetIfPossible()
    }

    /// 当外部传入的底栏高度发生变化（如首帧测量完成、大字号撑高、键盘弹出归零或收起恢复）时立即同步。
    func updateDesiredBottomInset(_ inset: CGFloat) {
        let normalized = max(0, inset)
        let changed = abs(desiredBottomInset - normalized) > 0.25
        desiredBottomInset = normalized
        if changed && trackedContainers.allObjects.isEmpty {
            remainingMountRetries = max(remainingMountRetries, 2)
        }
        applyInsetIfPossible()
    }

    /// 容器卸载时仅撤销本桥接写入的增量，保留其他功能已经设置的留白。
    func resetAppliedInsets() {
        backdrop?.reset()
        for controller in trackedContainers.allObjects {
            updateInset(on: controller, contribution: 0)
        }
        trackedContainers.removeAllObjects()
        tabBarContributions.removeAll()
        remainingMountRetries = 0
        lastReportedBridgeStatus = nil
    }

    private func updateInset(on controller: UIViewController, contribution: CGFloat) {
        let id = ObjectIdentifier(controller)
        let previous = tabBarContributions[id, default: 0]
        guard abs(contribution - previous) > 0.25 else { return }
        var insets = controller.additionalSafeAreaInsets
        insets.bottom += contribution - previous
        // UIKit 修改安全区时可能同步通知布局；先记录本次增量，避免回调里重复加一次。
        tabBarContributions[id] = contribution == 0 ? nil : contribution
        controller.additionalSafeAreaInsets = insets
        controller.viewIfLoaded?.setNeedsLayout()
    }

    private func applyInsetIfPossible() {
        guard let window, let hostVC = nearestViewController() else {
            backdrop?.reset()
            return
        }

        let targets = topLevelUIKitContainers(in: hostVC)
        // 采样与安全区是两项独立判断。即使源不唯一或整个栏被隐藏，也不改变下方 inset 的写入规则。
        if desiredBottomInset > 0 && GlassExperiment.sampling {
            backdrop?.update(host: hostVC, candidates: targets, window: window)
        } else {
            backdrop?.reset()
        }
        let targetIdentifiers = Set(targets.map(ObjectIdentifier.init))

        // 容器换页时撤销旧容器的增量，然后只在每条分支的最外层容器追加一次。
        let liveContainers = trackedContainers.allObjects
        let liveIdentifiers = Set(liveContainers.map(ObjectIdentifier.init))
        tabBarContributions = tabBarContributions.filter { liveIdentifiers.contains($0.key) }
        for previous in liveContainers where !targetIdentifiers.contains(ObjectIdentifier(previous)) {
            updateInset(on: previous, contribution: 0)
            trackedContainers.remove(previous)
        }
        for container in targets {
            trackedContainers.add(container)
            updateInset(on: container, contribution: desiredBottomInset)
        }

        let hasUIKitContainer = !targets.isEmpty
        reportBridgeStatusIfNeeded(hasUIKitContainer)

        if hasUIKitContainer {
            remainingMountRetries = 0
        } else if remainingMountRetries > 0 && !isRetryScheduled {
            // 首帧尚未发现 UIKit 子容器时，在下一轮主队列 tick 补检一次，接住同帧延迟 addChild 的情况；
            // 纯 SwiftUI 内容重试满 3 次后自动停止，不会空转。
            remainingMountRetries -= 1
            isRetryScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isRetryScheduled = false
                self.applyInsetIfPossible()
            }
        }
    }

    /// 通过 `DispatchQueue.main.async` 异步回写 SwiftUI 状态，遵守 SwiftUI 规范，
    /// 绝不在 `updateUIView` / `layoutSubviews` 同步执行期间修改 `@State`。
    private func reportBridgeStatusIfNeeded(_ hasUIKitContainer: Bool) {
        guard lastReportedBridgeStatus != hasUIKitContainer else { return }
        lastReportedBridgeStatus = hasUIKitContainer
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lastReportedBridgeStatus == hasUIKitContainer else { return }
            self.onBridgeStatusChange?(hasUIKitContainer)
        }
    }

    /// 沿 UIKit 响应者链向上查找挂载 `RootTabLayout` 的最近宿主 `UIViewController`。
    private func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let viewController = current as? UIViewController {
                return viewController
            }
            responder = current.next
        }
        return nil
    }

    /// 在宿主控制器的直接/间接 `children` 中查找每条分支最顶层的 `UITabBarController` 或 `UINavigationController`。
    /// - 命中顶层容器后立即停止向该分支继续深入，保证 `TabView { NavigationStack { ... } }` 只对 `UITabBarController`
    ///   写入一次安全区增量，绝不和内部 `UINavigationController` 重复叠加；
    /// - 不遍历 `presentedViewController`，因此不会误伤弹窗、Sheet 或全屏模态页。
    private func topLevelUIKitContainers(in root: UIViewController) -> [UIViewController] {
        var result: [UIViewController] = []
        var visited = Set<ObjectIdentifier>()

        func walkChildren(of controller: UIViewController) {
            for child in controller.children {
                guard visited.insert(ObjectIdentifier(child)).inserted else { continue }
                if child is UITabBarController || child is UINavigationController {
                    result.append(child)
                    continue
                }
                walkChildren(of: child)
            }
        }

        walkChildren(of: root)
        return result
    }
}

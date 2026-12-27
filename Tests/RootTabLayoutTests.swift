import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 用真实 SwiftUI 导航容器测量边界，避免只检查某个常量或源码字符串就宣称布局已修复。
/// 测试不登录、不访问后端；键盘通知通过独立 `NotificationCenter` 隔离，键盘安全区用宿主 inset 模拟，
/// 真机键盘动画仍需人工验收。
@MainActor
final class RootTabLayoutTests: XCTestCase {
    func testSwiftUIInsetTracksMeasuredDockWithoutNavigationContainer() async throws {
        // 不放 TabView / NavigationStack，迫使根布局使用 SwiftUI 的 safeAreaInset 分支。
        let root = RootTabLayout {
            GeometryReader { proxy in
                LayoutProbe(identifier: "layout.inset").frame(height: proxy.safeAreaInsets.bottom)
            }
        } bar: {
            RootTabBarDock(selection: .constant(.home), enableBlur: false)
                .background(LayoutProbe(identifier: "layout.bar"))
        }
        try await withHostedView(root) { window, controller in
            try await self.waitUntil(window, stage: "纯 SwiftUI 内容只收到一次完整避让") {
                guard let inset = self.optionalFrame("layout.inset", in: window),
                      let bar = self.optionalFrame("layout.bar", in: window) else { return false }
                // 首帧的探针可能还没有尺寸，等到外框贴底并且内容已收到避让高度再断言。
                return abs(bar.height - Tokens.TabBar.totalDockHeight) < 1 &&
                    abs(bar.maxY - self.safeAreaMaxY(of: controller, in: window)) < 1 &&
                    abs(inset.height - controller.view.safeAreaInsets.bottom - bar.height) < 1
            }
            // 只给内容追加一次 Dock 高度。胶囊向下借用的是系统已预留的空间，不能再算进避让高度。
            let bar = try self.frame("layout.bar", in: window)
            XCTAssertEqual(bar.height, Tokens.TabBar.totalDockHeight, accuracy: 1)
            XCTAssertEqual(bar.maxY, self.safeAreaMaxY(of: controller, in: window), accuracy: 1)
        }
    }

    func testNavigationPageFooterStaysAboveTabBar() async throws {
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            LayoutFixture(usesPageInset: false, notificationCenter: notificationCenter)
        ) { window, _ in
            // 首次挂载的系统 TabView 可能暂留自己的底部空间；本断言检查页脚完整可见且不重叠，
            // 不要求页面自带的安全区留白也为零。同时显式等待页脚高度与底栏贴底都收敛，
            // 避免首帧安全区尚未传播完时就提前放行导致断言偶发失败。
            try await self.waitForLayout(window, stage: "导航页首次挂载与底栏贴底") { footer, bar in
                abs(footer.height - 80) < 1 &&
                    footer.maxY <= bar.minY + 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }
            let footer = try self.frame("layout.footer", in: window)
            let bar = try self.frame("layout.bar", in: window)
            XCTAssertEqual(footer.height, 80, accuracy: 1)
            XCTAssertLessThanOrEqual(footer.maxY, bar.minY + 1)
            // 底栏应直接抵达安全区上沿，不能残留一段把整条菜单抬高的外部留白。
            XCTAssertEqual(bar.maxY, window.bounds.maxY - window.safeAreaInsets.bottom, accuracy: 1,
                           "底栏必须贴住 Home 指示条安全区上沿")
        }
    }

    func testNotebookStylePageInsetStaysAboveTabBar() async throws {
        // 自由练习保留页面内部的 safeAreaInset；它也必须遵守根布局分配给 TabView 的高度。
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            LayoutFixture(usesPageInset: true, notificationCenter: notificationCenter)
        ) { window, _ in
            try await self.waitForLayout(window, stage: "safeAreaInset 页脚与底栏对齐") { footer, bar in
                abs(footer.height - 80) < 1 &&
                    abs(footer.maxY - bar.minY) < 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }
            XCTAssertLessThanOrEqual(try self.frame("layout.footer", in: window).maxY,
                                     try self.frame("layout.bar", in: window).minY + 1)
        }
    }

    func testKeyboardRemovesBarSpaceAndRestoresItAfterHiding() async throws {
        // 使用独立通知中心隔离键盘广播，既不干扰测试宿主 App 的真实窗口，也避免受外部系统通知串扰。
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            LayoutFixture(usesPageInset: false, notificationCenter: notificationCenter)
        ) { window, controller in
            try await self.waitForLayout(window, stage: "键盘弹出前初始布局收敛") { footer, bar in
                abs(footer.height - 80) < 1 &&
                    footer.maxY <= bar.minY + 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }
            // 记录初始底部安全区与屏幕边界，用于后续校验安全区增减已真实生效。
            let baseBottomInset = controller.view.safeAreaInsets.bottom
            let screen = window.windowScene?.screen.bounds ?? UIScreen.main.bounds

            // 通知只控制底栏可见性；模拟的系统安全区负责缩短正文，验证两者没有重复补偿高度。
            controller.additionalSafeAreaInsets.bottom = 300
            notificationCenter.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: screen.maxY - 300, width: screen.width, height: 300),
                UIResponder.keyboardAnimationDurationUserInfoKey: 0
            ])
            try await self.waitUntil(window, stage: "键盘弹出后隐藏底栏并贴住新安全区") {
                // 先确认 300pt 模拟安全区已传播到控制器视图，避免拿旧一帧安全区误判。
                guard controller.view.safeAreaInsets.bottom >= baseBottomInset + 300 - 1 else {
                    return false
                }
                let expectedFooterMaxY = self.safeAreaMaxY(of: controller, in: window)
                // 轮询期间使用非断言的 optionalFrame：视图短暂尚未挂载时只返回 nil 继续等待，
                // 不能使用 try? frame(...)（其内部的 XCTUnwrap 会直接向 XCTest 记录失败）。
                guard self.find("layout.bar", in: window) == nil,
                      let footer = self.optionalFrame("layout.footer", in: window) else {
                    return false
                }
                return abs(footer.maxY - expectedFooterMaxY) < 1
            }
            XCTAssertNil(self.find("layout.bar", in: window), "键盘上方不能再出现 TabBar")
            XCTAssertEqual(try self.frame("layout.footer", in: window).maxY,
                           self.safeAreaMaxY(of: controller, in: window), accuracy: 1,
                           "底栏隐藏后不能留下空白占位，输入栏应贴住新的安全区下沿")

            controller.additionalSafeAreaInsets.bottom = 0
            notificationCenter.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: [
                UIResponder.keyboardAnimationDurationUserInfoKey: 0
            ])
            try await self.waitForLayout(window, stage: "键盘收起后恢复底栏与安全区") { footer, bar in
                abs(controller.view.safeAreaInsets.bottom - baseBottomInset) < 1 &&
                    abs(footer.maxY - bar.minY) < 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }
            XCTAssertEqual(try self.frame("layout.footer", in: window).maxY,
                           try self.frame("layout.bar", in: window).minY, accuracy: 1)
        }
    }

    func testReaderPushRemovesBarSpaceAndPopRestoresIt() async throws {
        // 使用生产修饰器与单层值类型 NavigationStack(path:) 驱动真实 push/pop，
        // 每步都等待底层 UINavigationController 栈深到位且转场动画彻底结束（transitionCoordinator == nil），
        // 避免在 0.35s UIKit 导航动画进行中连续发起下一次 push/pop 导致进程偶发崩溃。
        let route = ReaderLayoutRoute()
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            ReaderLayoutFixture(route: route, notificationCenter: notificationCenter)
        ) { window, controller in
            try await self.waitUntil(window, stage: "课程目录初始挂载与底栏就位") {
                guard let nav = self.findNavigationController(in: controller),
                      nav.viewControllers.count == 1,
                      nav.transitionCoordinator == nil,
                      let bar = self.optionalFrame("layout.bar", in: window) else {
                    return false
                }
                return abs(bar.height - 62) < 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }

            route.path.append(.reader)
            try await self.waitUntil(window, stage: "推入阅读页并完成转场") {
                guard let nav = self.findNavigationController(in: controller),
                      nav.viewControllers.count == 2,
                      nav.transitionCoordinator == nil else {
                    return false
                }
                let expectedFooterMaxY = self.safeAreaMaxY(of: controller, in: window)
                guard self.find("layout.bar", in: window) == nil,
                      let footer = self.optionalFrame("layout.footer", in: window) else {
                    return false
                }
                return abs(footer.maxY - expectedFooterMaxY) < 1
            }
            XCTAssertNil(self.find("layout.bar", in: window))
            XCTAssertEqual(try self.frame("layout.footer", in: window).maxY,
                           self.safeAreaMaxY(of: controller, in: window), accuracy: 1,
                           "阅读页播放器应到达安全区下沿，不能保留主菜单的空白")

            // 听写页同样请求隐藏底栏。等待压栈动画完整结束，再返回正文页。
            route.path.append(.dictation)
            try await self.waitUntil(window, stage: "从阅读页推入听写页并完成转场") {
                guard let nav = self.findNavigationController(in: controller),
                      nav.viewControllers.count == 3,
                      nav.transitionCoordinator == nil else {
                    return false
                }
                return self.find("layout.dictation", in: window) != nil &&
                    self.find("layout.bar", in: window) == nil
            }
            XCTAssertNotNil(self.find("layout.dictation", in: window), "听写页视图应已完成挂载")
            XCTAssertNil(self.find("layout.bar", in: window), "听写页期间主菜单必须保持隐藏")

            route.path.removeLast()
            try await self.waitUntil(window, stage: "从听写页返回阅读页并完成转场") {
                guard let nav = self.findNavigationController(in: controller),
                      nav.viewControllers.count == 2,
                      nav.transitionCoordinator == nil else {
                    return false
                }
                let expectedFooterMaxY = self.safeAreaMaxY(of: controller, in: window)
                guard self.find("layout.dictation", in: window) == nil,
                      self.find("layout.bar", in: window) == nil,
                      let footer = self.optionalFrame("layout.footer", in: window) else {
                    return false
                }
                return abs(footer.maxY - expectedFooterMaxY) < 1
            }
            // 主动跨过 RootTabLayout 的 50ms 防抖恢复窗口，验证返回阅读页后不会在防抖到期时误把底栏重新弹出。
            try await Task.sleep(nanoseconds: 100_000_000)
            window.layoutIfNeeded()
            XCTAssertNil(self.find("layout.bar", in: window), "听写返回阅读页并跨过防抖窗口后，主菜单仍应保持隐藏")
            XCTAssertEqual(try self.frame("layout.footer", in: window).maxY,
                           self.safeAreaMaxY(of: controller, in: window), accuracy: 1,
                           "听写返回阅读页后，播放器应继续贴住安全区下沿")

            route.path.removeLast()
            try await self.waitUntil(window, stage: "从阅读页返回目录并恢复主菜单") {
                guard let nav = self.findNavigationController(in: controller),
                      nav.viewControllers.count == 1,
                      nav.transitionCoordinator == nil,
                      let bar = self.optionalFrame("layout.bar", in: window) else {
                    return false
                }
                return abs(bar.height - 62) < 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }
            XCTAssertNotNil(self.find("layout.bar", in: window), "返回目录后必须恢复主菜单")
        }
    }

    func testRapidHideRestoreHideKeepsBarHiddenAfterDebounceWindow() async throws {
        // 专门验证 RootTabLayout 的 50ms 防抖恢复任务取消逻辑：
        // 先从可见态起步确认底栏真实挂载，再切到隐藏态 -> 短暂释放（触发 50ms 延迟任务）-> 立即再次隐藏，
        // 跨过防抖窗口后底栏必须保持隐藏，直到真正不再请求隐藏后才恢复显示。
        let state = PreferenceToggleState(hidesBar: false)
        let notificationCenter = NotificationCenter()
        try await withHostedView(
            PreferenceToggleFixture(state: state, notificationCenter: notificationCenter)
        ) { window, _ in
            // 先确认内容和底栏都已完成首次挂载，避免首帧尚未渲染时误把 nil 当成“已隐藏”。
            try await self.waitUntil(window, stage: "防抖测试初始挂载可见底栏") {
                guard self.find("layout.content", in: window) != nil,
                      let bar = self.optionalFrame("layout.bar", in: window) else { return false }
                return abs(bar.height - 58) < 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }

            state.hidesBar = true
            try await self.waitUntil(window, stage: "切入隐藏态移除底栏") {
                self.find("layout.bar", in: window) == nil
            }

            // 模拟转场瞬间前页消失、新页紧接着出现：先释放隐藏偏好，让出一帧启动 50ms 恢复任务，再立刻重新声明隐藏。
            state.hidesBar = false
            window.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 15_000_000)
            state.hidesBar = true
            window.layoutIfNeeded()

            // 跨过 50ms 防抖延迟窗口，确认已取消的恢复任务不会错误把底栏恢复出来。
            try await Task.sleep(nanoseconds: 100_000_000)
            window.layoutIfNeeded()
            XCTAssertNil(self.find("layout.bar", in: window), "防抖窗口内重新请求隐藏后，取消的恢复任务不能再显示底栏")

            // 最终真正结束隐藏后，底栏应在防抖窗口结束后恢复并贴住安全区上沿。
            state.hidesBar = false
            try await self.waitUntil(window, stage: "真正释放隐藏偏好后恢复底栏") {
                guard let bar = self.optionalFrame("layout.bar", in: window) else { return false }
                return abs(bar.height - 58) < 1 &&
                    abs(bar.maxY - (window.bounds.maxY - window.safeAreaInsets.bottom)) < 1
            }
            XCTAssertNotNil(self.find("layout.bar", in: window), "释放隐藏偏好后必须恢复底栏")
        }
    }

    func testKeyboardVisibilityIgnoresOffscreenAndZeroHeightFrames() {
        let screen = CGRect(x: 0, y: 0, width: 390, height: 844)
        XCTAssertTrue(RootKeyboardVisibility.isVisible(
            frame: CGRect(x: 0, y: 544, width: 390, height: 300), screen: screen))
        XCTAssertFalse(RootKeyboardVisibility.isVisible(
            frame: CGRect(x: 0, y: 844, width: 390, height: 300), screen: screen))
        XCTAssertFalse(RootKeyboardVisibility.isVisible(
            frame: CGRect(x: 0, y: 800, width: 390, height: 0), screen: screen))
        XCTAssertFalse(RootKeyboardVisibility.isVisible(
            frame: CGRect(x: 500, y: 544, width: 390, height: 300), screen: screen))
    }

    // MARK: - 宿主窗口生命周期管理与布局诊断工具

    /// 在真实 `UIWindowScene` 中挂载待测 SwiftUI 视图，并在闭包正常返回或抛出错误时都保证完整异步拆除，
    /// 杜绝旧窗口的 appearance transition 泄漏到下一个测试用例。
    private func withHostedView<Content: View>(
        _ rootView: Content,
        body: @MainActor (UIWindow, UIHostingController<AnyView>) async throws -> Void
    ) async throws {
        let (window, controller) = try host(rootView)
        do {
            try await body(window, controller)
        } catch {
            await tearDownHost(window, controller: controller)
            throw error
        }
        await tearDownHost(window, controller: controller)
    }

    private func host<Content: View>(_ rootView: Content) throws -> (UIWindow, UIHostingController<AnyView>) {
        let controller = UIHostingController(rootView: AnyView(rootView))
        // App 使用 Scene 生命周期；测试窗口也绑定同一个 scene，才能让 UIKit 正确传播
        // 系统栏可见性和键盘安全区。脱离 scene 的窗口不能代表真实导航容器的布局环境。
        let scene = try XCTUnwrap(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "测试宿主缺少可用的 UIWindowScene"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return (window, controller)
    }

    /// 完整拆除测试窗口：
    /// 1. 若存在未结束的导航转场动画，先等其自然收尾；
    /// 2. 将 `UIHostingController` 内容替换为空视图并刷新一帧，触发 SwiftUI `onDisappear` 与异步任务取消；
    /// 3. 先隐藏窗口并让出一帧，让 UIKit 成对完成 `viewWillDisappear` / `viewDidDisappear` 生命周期，
    ///    再解绑根控制器与 Scene，避免同步打断 appearance transition 产生 Unbalanced 告警或崩溃。
    private func tearDownHost(_ window: UIWindow, controller: UIHostingController<AnyView>) async {
        await waitForIdleNavigationTransitions(in: controller, window: window)
        controller.rootView = AnyView(EmptyView())
        window.layoutIfNeeded()
        await yieldMainFrame()
        window.isHidden = true
        await yieldMainFrame()
        window.rootViewController = nil
        window.windowScene = nil
        await yieldMainFrame()
    }

    /// 让出主线程执行器约一帧，供 UIKit 与 SwiftUI 完成当前挂载/卸载队列回调。
    private func yieldMainFrame() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 20_000_000)
    }

    /// 拆除窗口前检查是否有进行中的 `UINavigationController` 转场，最多等待 2 秒让其平稳结束。
    private func waitForIdleNavigationTransitions(in controller: UIViewController, window: UIWindow) async {
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            window.layoutIfNeeded()
            let hasActiveTransition = allNavigationControllers(in: controller).contains {
                $0.transitionCoordinator != nil
            }
            if !hasActiveTransition { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// 将控制器安全区下沿统一换算到 window 坐标系，确保与 `frame(_:in:)` 处于同一坐标空间。
    private func safeAreaMaxY(of controller: UIViewController, in window: UIWindow) -> CGFloat {
        controller.view.convert(controller.view.safeAreaLayoutGuide.layoutFrame, to: window).maxY
    }

    /// 断言式查询测量点在窗口坐标系中的 frame：仅用于布局收敛后的最终断言；
    /// 若在 `waitUntil` 轮询阶段使用，请改用不会记录失败的 `optionalFrame(_:in:)`。
    private func frame(_ identifier: String, in window: UIWindow) throws -> CGRect {
        let view = try XCTUnwrap(find(identifier, in: window))
        return view.convert(view.bounds, to: window)
    }

    /// 非断言地查询测量点在窗口坐标系中的 frame：
    /// 专供 `waitUntil` 轮询条件和超时诊断日志使用。
    /// 说明：Swift XCTest 的 `XCTUnwrap` 在值为 `nil` 时会先向当前用例写入一条失败记录再抛出异常，
    /// 即使外层写了 `try?` 也无法撤销这条失败记录；因此轮询视图是否已挂载时必须用普通可选返回。
    private func optionalFrame(_ identifier: String, in window: UIWindow) -> CGRect? {
        guard let view = find(identifier, in: window) else { return nil }
        return view.convert(view.bounds, to: window)
    }

    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let match = find(identifier, in: child) { return match }
        }
        return nil
    }

    /// 查找当前选中 Tab 下的底层 `UINavigationController`，用于校验 push/pop 栈深和转场状态。
    private func findNavigationController(in controller: UIViewController) -> UINavigationController? {
        if let nav = controller as? UINavigationController {
            return nav
        }
        if let tabs = controller as? UITabBarController, let selected = tabs.selectedViewController {
            if let match = findNavigationController(in: selected) {
                return match
            }
        }
        for child in controller.children {
            if let match = findNavigationController(in: child) {
                return match
            }
        }
        return nil
    }

    /// 收集控制器树中全部 `UINavigationController`（按对象身份去重），用于清理与超时诊断。
    private func allNavigationControllers(in controller: UIViewController) -> [UINavigationController] {
        var visited = Set<ObjectIdentifier>()
        var result: [UINavigationController] = []

        func walk(_ current: UIViewController) {
            let identifier = ObjectIdentifier(current)
            guard visited.insert(identifier).inserted else { return }
            if let nav = current as? UINavigationController {
                result.append(nav)
            }
            if let tabs = current as? UITabBarController, let viewControllers = tabs.viewControllers {
                for item in viewControllers {
                    walk(item)
                }
            }
            for child in current.children {
                walk(child)
            }
        }

        walk(controller)
        return result
    }

    private func waitForLayout(
        _ window: UIWindow,
        stage: String,
        timeout: TimeInterval = 5.0,
        matches: (CGRect, CGRect) -> Bool
    ) async throws {
        try await waitUntil(window, stage: stage, timeout: timeout) {
            guard let footer = self.optionalFrame("layout.footer", in: window),
                  let bar = self.optionalFrame("layout.bar", in: window) else { return false }
            return footer.height > 0 && bar.height > 0 && matches(footer, bar)
        }
    }

    /// 基于墙钟截止时间轮询 SwiftUI 布局收敛状态：
    /// - 正常情况下首帧或动画结束当即返回，不引入固定盲等；
    /// - 至少保底尝试 3 次，避免模拟器瞬间卡顿一次就把全部预算耗尽；
    /// - 超时后输出完整布局与导航栈诊断并立即抛出 `CancellationError` 中止当前用例，防止后续级联噪音报错。
    private func waitUntil(
        _ window: UIWindow,
        stage: String,
        timeout: TimeInterval = 5.0,
        matches: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var attempts = 0
        while attempts < 3 || Date() < deadline {
            attempts += 1
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        // 超时只输出布局尺寸与导航栈深度，不包含账号或网络数据，便于区分系统栏留白、根底栏占位与转场滞留。
        // 这里同样使用非断言的 optionalFrame，避免超时诊断打印本身再额外追加两条 XCTUnwrap 失败。
        print("布局诊断 stage=\(stage) attempts=\(attempts) window=\(window.bounds) safe=\(window.safeAreaInsets) footer=\(String(describing: optionalFrame("layout.footer", in: window))) bar=\(String(describing: optionalFrame("layout.bar", in: window)))")
        if let root = window.rootViewController { logLayout(root) }
        XCTFail("SwiftUI 布局未在时限内达到预期的边界关系（阶段：\(stage)）")
        throw CancellationError()
    }

    private func logLayout(_ controller: UIViewController) {
        print("容器 \(type(of: controller)) frame=\(controller.view.frame) safe=\(controller.view.safeAreaInsets) additional=\(controller.additionalSafeAreaInsets)")
        if let tabs = controller as? UITabBarController {
            print("系统底栏 hidden=\(tabs.tabBar.isHidden) frame=\(tabs.tabBar.frame)")
        }
        if let nav = controller as? UINavigationController {
            print("导航栈 depth=\(nav.viewControllers.count) transitioning=\(nav.transitionCoordinator != nil)")
        }
        for child in controller.children { logLayout(child) }
    }
}

private struct LayoutFixture: View {
    let usesPageInset: Bool
    let notificationCenter: NotificationCenter

    var body: some View {
        RootTabLayout(notificationCenter: notificationCenter) {
            TabView {
                NavigationStack {
                    Group {
                        if usesPageInset {
                            GeometryReader { _ in
                                ScrollView { Color.clear.frame(height: 1_200) }
                            }
                            .safeAreaInset(edge: .bottom, spacing: 0) { footer }
                        } else {
                            VStack(spacing: 0) {
                                ScrollView { Color.clear.frame(height: 1_200) }
                                footer
                            }
                        }
                    }
                    .navigationTitle("布局回归")
                    .navigationBarTitleDisplayMode(.inline)
                }
                .tabItem { Label("测试", systemImage: "house") }
                .toolbar(.hidden, for: .tabBar)
                // 与生产结构一样保留五个 Tab，让系统按真实多入口导航方式创建底栏容器。
                ForEach(1..<5) { index in
                    NavigationStack { Text("其他页面 \(index)") }
                        .tabItem { Label("入口 \(index)", systemImage: "book") }
                        .toolbar(.hidden, for: .tabBar)
                }
            }
            .toolbar(.hidden, for: .tabBar)
        } bar: {
            // 让 UIKit 桥接、键盘归零与恢复都走正式 Dock，不用旧的固定高度替身。
            RootTabBarDock(selection: .constant(.home), enableBlur: false)
                .background(LayoutProbe(identifier: "layout.bar"))
        }
    }

    private var footer: some View {
        LayoutProbe(identifier: "layout.footer").frame(height: 80)
    }
}

/// 与生产课文/听写路由一致的纯值类型目的地：
/// 用单层 `NavigationStack(path:)` 替代两层嵌套 `.navigationDestination(isPresented:)`，
/// 既贴近生产架构，又避免嵌套布尔路由在快速 push/pop 时触发 SwiftUI/UIKit 协调器崩溃。
private enum ReaderLayoutPage: Hashable {
    case reader
    case dictation
}

/// 路由状态只供测试驱动真实 push/pop，不连接登录会话或网络。
@MainActor
private final class ReaderLayoutRoute: ObservableObject {
    @Published var path: [ReaderLayoutPage] = []
}

private struct ReaderLayoutFixture: View {
    @ObservedObject var route: ReaderLayoutRoute
    let notificationCenter: NotificationCenter

    var body: some View {
        RootTabLayout(notificationCenter: notificationCenter) {
            TabView {
                NavigationStack(path: $route.path) {
                    Text("课程列表")
                        .navigationDestination(for: ReaderLayoutPage.self) { page in
                            switch page {
                            case .reader:
                                VStack(spacing: 0) {
                                    ScrollView { Color.clear.frame(height: 1_200) }
                                    LayoutProbe(identifier: "layout.footer").frame(height: 80)
                                }
                                .modifier(LessonHidesRootTabBar())
                            case .dictation:
                                LayoutProbe(identifier: "layout.dictation")
                                    .modifier(LessonHidesRootTabBar())
                            }
                        }
                }
                .tabItem { Label("课文", systemImage: "book") }
                .toolbar(.hidden, for: .tabBar)
            }
            .toolbar(.hidden, for: .tabBar)
        } bar: {
            LayoutProbe(identifier: "layout.bar").frame(height: 62)
        }
    }
}

/// 仅供测试驱动 `RootTabBarHiddenKey` 偏好快速翻转的轻量状态对象。
@MainActor
private final class PreferenceToggleState: ObservableObject {
    @Published var hidesBar: Bool

    init(hidesBar: Bool) {
        self.hidesBar = hidesBar
    }
}

private struct PreferenceToggleFixture: View {
    @ObservedObject var state: PreferenceToggleState
    let notificationCenter: NotificationCenter

    var body: some View {
        RootTabLayout(notificationCenter: notificationCenter) {
            LayoutProbe(identifier: "layout.content")
                .preference(key: RootTabBarHiddenKey.self, value: state.hidesBar)
        } bar: {
            LayoutProbe(identifier: "layout.bar").frame(height: 58)
        }
    }
}

/// 用透明 UIView 作为测量点，可以直接读取 UIKit 最终布局后的坐标，不干预业务视图。
private struct LayoutProbe: UIViewRepresentable {
    let identifier: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.accessibilityIdentifier = identifier
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) { }
}

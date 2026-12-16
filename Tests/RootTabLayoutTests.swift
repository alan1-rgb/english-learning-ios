import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 用真实 SwiftUI 导航容器测量边界，避免只检查某个常量或源码字符串就宣称布局已修复。
/// 测试不登录、不访问后端；键盘安全区用宿主 inset 模拟，真机键盘动画仍需人工验收。
@MainActor
final class RootTabLayoutTests: XCTestCase {
    func testNavigationPageFooterStaysAboveTabBar() async throws {
        let (window, _) = host(usesPageInset: false)
        defer { window.isHidden = true }
        // 首次挂载的系统 TabView 可能暂留自己的底部空间；本断言检查页脚完整可见且不重叠，
        // 不要求页面自带的安全区留白也为零。键盘展开后的紧贴要求在下面单独精确验证。
        try await waitForLayout(window) { footer, bar in
            footer.maxY <= bar.minY + 1
        }
        let footer = try frame("layout.footer", in: window)
        let bar = try frame("layout.bar", in: window)
        XCTAssertEqual(footer.height, 80, accuracy: 1)
        XCTAssertLessThanOrEqual(footer.maxY, bar.minY + 1)
        // 底栏应直接抵达安全区上沿，不能残留一段把整条菜单抬高的外部留白。
        XCTAssertEqual(bar.maxY, window.bounds.maxY - window.safeAreaInsets.bottom, accuracy: 1,
                       "底栏必须贴住 Home 指示条安全区上沿")
    }

    func testNotebookStylePageInsetStaysAboveTabBar() async throws {
        // 自由练习保留页面内部的 safeAreaInset；它也必须遵守根布局分配给 TabView 的高度。
        let (window, _) = host(usesPageInset: true)
        defer { window.isHidden = true }
        try await waitForLayout(window) { footer, bar in
            abs(footer.maxY - bar.minY) < 1
        }
        XCTAssertLessThanOrEqual(try frame("layout.footer", in: window).maxY,
                                 try frame("layout.bar", in: window).minY + 1)
    }

    func testKeyboardRemovesBarSpaceAndRestoresItAfterHiding() async throws {
        let (window, controller) = host(usesPageInset: false)
        defer { window.isHidden = true }
        try await waitForLayout(window) { footer, bar in footer.maxY <= bar.minY + 1 }
        // 恢复时重新测量底栏边界，不缓存首次挂载时仍可能含系统 TabBar 留白的页脚坐标。
        let screen = UIScreen.main.bounds

        // 通知只控制底栏可见性；模拟的系统安全区负责缩短正文，验证两者没有重复补偿高度。
        controller.additionalSafeAreaInsets.bottom = 300
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: screen.maxY - 300, width: screen.width, height: 300),
            UIResponder.keyboardAnimationDurationUserInfoKey: 0
        ])
        try await waitUntil(window) {
            self.find("layout.bar", in: window) == nil &&
                abs(((try? self.frame("layout.footer", in: window).maxY) ?? 0)
                    - controller.view.safeAreaLayoutGuide.layoutFrame.maxY) < 1
        }
        XCTAssertNil(find("layout.bar", in: window), "键盘上方不能再出现 TabBar")
        XCTAssertEqual(try frame("layout.footer", in: window).maxY,
                       controller.view.safeAreaLayoutGuide.layoutFrame.maxY, accuracy: 1,
                       "底栏隐藏后不能留下空白占位，输入栏应贴住新的安全区下沿")

        controller.additionalSafeAreaInsets.bottom = 0
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        try await waitForLayout(window) { footer, bar in
            abs(footer.maxY - bar.minY) < 1
        }
        XCTAssertEqual(try frame("layout.footer", in: window).maxY,
                       try frame("layout.bar", in: window).minY, accuracy: 1)
    }

    func testReaderPushRemovesBarSpaceAndPopRestoresIt() async throws {
        // 使用生产修饰器与真实 NavigationStack 推入/返回，覆盖视图缓存和偏好向上传递。
        let route = ReaderLayoutRoute()
        let controller = UIHostingController(rootView: ReaderLayoutFixture(route: route))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await waitUntil(window) { self.find("layout.bar", in: window) != nil }

        route.showsReader = true
        try await waitUntil(window) {
            self.find("layout.bar", in: window) == nil &&
                abs(((try? self.frame("layout.footer", in: window).maxY) ?? 0)
                    - controller.view.safeAreaLayoutGuide.layoutFrame.maxY) < 1
        }
        XCTAssertNil(find("layout.bar", in: window))
        XCTAssertEqual(try frame("layout.footer", in: window).maxY,
                       controller.view.safeAreaLayoutGuide.layoutFrame.maxY, accuracy: 1,
                       "阅读页播放器应到达安全区下沿，不能保留主菜单的空白")

        // 听写也请求隐藏底栏。返回正文后，要等听写探针消失并确认播放器仍贴着安全区。
        route.showsDictation = true
        try await waitUntil(window) {
            self.find("layout.dictation", in: window) != nil && self.find("layout.bar", in: window) == nil
        }
        route.showsDictation = false
        try await waitUntil(window) {
            self.find("layout.dictation", in: window) == nil && self.find("layout.bar", in: window) == nil &&
                abs(((try? self.frame("layout.footer", in: window).maxY) ?? 0)
                    - controller.view.safeAreaLayoutGuide.layoutFrame.maxY) < 1
        }
        route.showsReader = false
        try await waitUntil(window) { self.find("layout.bar", in: window) != nil }
        XCTAssertNotNil(find("layout.bar", in: window), "返回目录后必须恢复主菜单")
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

    private func host(usesPageInset: Bool) -> (UIWindow, UIHostingController<LayoutFixture>) {
        let controller = UIHostingController(rootView: LayoutFixture(usesPageInset: usesPageInset))
        // App 使用 Scene 生命周期；测试窗口也绑定同一个 scene，才能让 UIKit 正确传播
        // 系统栏可见性和键盘安全区。脱离 scene 的窗口不能代表真实导航容器的布局环境。
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first!
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return (window, controller)
    }

    private func frame(_ identifier: String, in window: UIWindow) throws -> CGRect {
        let view = try XCTUnwrap(find(identifier, in: window))
        return view.convert(view.bounds, to: window)
    }

    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for child in view.subviews {
            if let match = find(identifier, in: child) { return match }
        }
        return nil
    }

    private func waitForLayout(_ window: UIWindow, matches: (CGRect, CGRect) -> Bool) async throws {
        try await waitUntil(window) {
            guard let footerView = self.find("layout.footer", in: window),
                  let barView = self.find("layout.bar", in: window) else { return false }
            let footer = footerView.convert(footerView.bounds, to: window)
            let bar = barView.convert(barView.bounds, to: window)
            return footer.height > 0 && bar.height > 0 && matches(footer, bar)
        }
    }

    private func waitUntil(_ window: UIWindow, matches: () -> Bool) async throws {
        // 等待 SwiftUI 真正提交布局；只在条件尚未满足时让出主线程，不依赖固定的一次延时。
        for _ in 0..<100 {
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        // 超时只输出布局尺寸，不包含账号或网络数据，便于区分系统栏留白和根底栏占位。
        print("布局诊断 window=\(window.bounds) safe=\(window.safeAreaInsets) footer=\(String(describing: try? frame("layout.footer", in: window))) bar=\(String(describing: try? frame("layout.bar", in: window)))")
        if let root = window.rootViewController { logLayout(root) }
        XCTFail("SwiftUI 布局未在时限内达到预期的边界关系")
    }

    private func logLayout(_ controller: UIViewController) {
        print("容器 \(type(of: controller)) frame=\(controller.view.frame) safe=\(controller.view.safeAreaInsets) additional=\(controller.additionalSafeAreaInsets)")
        if let tabs = controller as? UITabBarController {
            print("系统底栏 hidden=\(tabs.tabBar.isHidden) frame=\(tabs.tabBar.frame)")
        }
        for child in controller.children { logLayout(child) }
    }
}

private struct LayoutFixture: View {
    let usesPageInset: Bool

    var body: some View {
        RootTabLayout {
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
            // 与正式底栏一致：46pt 项目、8pt 内距和仅顶部 4pt 外距。
            LayoutProbe(identifier: "layout.bar").frame(height: 58)
        }
    }

    private var footer: some View {
        LayoutProbe(identifier: "layout.footer").frame(height: 80)
    }
}

/// 路由状态只供测试驱动真实 push/pop，不连接登录会话或网络。
@MainActor
private final class ReaderLayoutRoute: ObservableObject {
    @Published var showsReader = false
    @Published var showsDictation = false
}

private struct ReaderLayoutFixture: View {
    @ObservedObject var route: ReaderLayoutRoute

    var body: some View {
        RootTabLayout {
            TabView {
                NavigationStack {
                    Text("课程列表")
                        .navigationDestination(isPresented: $route.showsReader) {
                            VStack(spacing: 0) {
                                ScrollView { Color.clear.frame(height: 1_200) }
                                LayoutProbe(identifier: "layout.footer").frame(height: 80)
                            }
                            .modifier(LessonHidesRootTabBar())
                            .navigationDestination(isPresented: $route.showsDictation) {
                                LayoutProbe(identifier: "layout.dictation").modifier(LessonHidesRootTabBar())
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

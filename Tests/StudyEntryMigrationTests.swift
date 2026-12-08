import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 挂载真正的聊天页，验证迁移后的入口位置、导航目的地和登录凭据。
/// 网络仍走生产 APIClient，只由已有测试工具拦截响应，不连接真实账号。
@MainActor
final class StudyEntryMigrationTests: XCTestCase {
    func testSpeakingTasksIsFirstRowAboveExistingConversationsAndUsesChatSession() async throws {
        try await assertEntryOpensTasks(
            conversations: chatJSON([chatSummaryFixture(title: "入口迁移测试会话")]),
            capabilities: chatJSON(chatCapabilitiesFixture()),
            loadedText: "入口迁移测试会话"
        )
    }

    func testSpeakingTasksRemainsAvailableWithEmptyChatsAndUnconfiguredAI() async throws {
        try await assertEntryOpensTasks(
            conversations: chatJSON([] as [[String: Any]]),
            capabilities: chatJSON(chatCapabilitiesFixture(configured: false)),
            loadedText: ChatListModel.unavailableMessage
        )
    }

    func testSpeakingTasksRemainsAvailableWhenChatRequestsFail() async throws {
        try await assertEntryOpensTasks(
            conversations: MockHTTPResponse(statusCode: 503),
            capabilities: MockHTTPResponse(statusCode: 503),
            loadedText: "对话列表加载失败，请重试。"
        )
    }

    private func assertEntryOpensTasks(
        conversations: MockHTTPResponse,
        capabilities: MockHTTPResponse,
        loadedText: String
    ) async throws {
        let harness = try NetworkTestHarness { request in
            // 如果入口误建了匿名客户端，这里会同时发现凭据丢失或请求没有经过测试会话。
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer chat-test-token")
            switch request.url?.path {
            case "/api/v1/ai/conversations": return conversations
            case "/api/v1/ai/conversations/capabilities": return capabilities
            case "/api/v1/speaking-tasks": return try speakingTasksJSON([] as [[String: Any]])
            case "/api/v1/me/speaking-task-completions": return try speakingTasksJSON([] as [[String: Any]])
            default:
                XCTFail("入口迁移测试出现未预期请求：\(request.url?.path ?? "")")
                return MockHTTPResponse(statusCode: 404)
            }
        }
        let controller = UIHostingController(rootView: ChatView(service: chatTestService(harness)))
        // 与 RootTabLayoutTests 一样绑定真实 Scene，才能让 NavigationStack 正常提交导航和布局。
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }

        // 等待接口结果真正显示，避免只测到网络请求尚未结束时的临时加载页面。
        try await waitUntil(window) {
            self.findAccessibilityElement(in: window) {
                $0.accessibilityLabel?.contains(loadedText) == true ||
                    ($0 as? UILabel)?.text?.contains(loadedText) == true
            } != nil
        }
        let list = try XCTUnwrap(findCollectionView(in: window))
        let firstIndex = IndexPath(item: 0, section: 0)
        let firstCell = try XCTUnwrap(list.cellForItem(at: firstIndex))
        XCTAssertNotNil(findAccessibilityElement(in: firstCell) {
            ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier == "chat.speakingTasks"
        }, "口语任务必须是第一行，位于能力提示、错误提示和已有会话之前")
        XCTAssertFalse(harness.requests.contains { $0.url?.path == "/api/v1/speaking-tasks" },
                       "只显示聊天页时不能提前加载任务目录")

        // iOS 16 起 SwiftUI List 由 UICollectionView 承载；走实际选中回调触发 NavigationLink，
        // 不另建一个任务页冒充导航结果。目的页发出的两个请求证明已有 SpeakingTasksView 已打开。
        let delegate = try XCTUnwrap(list.delegate)
        list.selectItem(at: firstIndex, animated: false, scrollPosition: [])
        delegate.collectionView?(list, didSelectItemAt: firstIndex)
        try await waitUntil(window) {
            let paths = Set(harness.requests.compactMap { $0.url?.path })
            return paths.contains("/api/v1/speaking-tasks") &&
                paths.contains("/api/v1/me/speaking-task-completions") &&
                self.findAccessibilityElement(in: window) {
                    ($0 as? UIAccessibilityIdentification)?.accessibilityIdentifier == "speakingTasks.empty"
                } != nil
        }
    }

    private func findCollectionView(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        for child in view.subviews {
            if let list = findCollectionView(in: child) { return list }
        }
        return nil
    }

    private func findAccessibilityElement(
        in root: NSObject,
        matching predicate: (NSObject) -> Bool
    ) -> NSObject? {
        // SwiftUI 的文字可能是虚拟辅助功能元素，不一定有对应 UIView。
        // 同时遍历两种子节点，并去重，防止容器把自身或同一元素重复暴露时形成循环。
        var pending = [root]
        var visited = Set<ObjectIdentifier>()
        while let element = pending.popLast() {
            guard visited.insert(ObjectIdentifier(element)).inserted else { continue }
            if predicate(element) { return element }
            if let view = element as? UIView { pending.append(contentsOf: view.subviews) }
            if let children = element.accessibilityElements {
                pending.append(contentsOf: children.compactMap { $0 as? NSObject })
            } else {
                let count = element.accessibilityElementCount()
                if count > 0 && count != NSNotFound {
                    for index in 0..<count {
                        if let child = element.accessibilityElement(at: index) as? NSObject {
                            pending.append(child)
                        }
                    }
                }
            }
        }
        return nil
    }

    private func waitUntil(_ window: UIWindow, matches: () -> Bool) async throws {
        // 让出主线程等待 SwiftUI 更新，只在条件未满足时短暂休眠，避免固定延迟掩盖竞态。
        for _ in 0..<150 {
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("聊天入口或口语任务目的页未在时限内显示")
        throw EntryTestError.timedOut
    }

    private enum EntryTestError: Error {
        case timedOut
    }
}

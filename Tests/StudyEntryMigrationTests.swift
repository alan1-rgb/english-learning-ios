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
            capabilities: chatJSON(chatCapabilitiesFixture())
        )
    }

    func testSpeakingTasksRemainsAvailableWithEmptyChatsAndUnconfiguredAI() async throws {
        try await assertEntryOpensTasks(
            conversations: chatJSON([] as [[String: Any]]),
            capabilities: chatJSON(chatCapabilitiesFixture(configured: false))
        )
    }

    func testSpeakingTasksRemainsAvailableWhenChatRequestsFail() async throws {
        try await assertEntryOpensTasks(
            conversations: MockHTTPResponse(statusCode: 503),
            capabilities: MockHTTPResponse(statusCode: 503)
        )
    }

    private func assertEntryOpensTasks(
        conversations: MockHTTPResponse,
        capabilities: MockHTTPResponse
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

        // 单元测试没有启用系统辅助功能客户端，SwiftUI 的虚拟文字节点不会稳定创建。
        // 改为等待真实网络和 List 单元格，再选择第一行；目的页请求证明第一行确实是口语入口。
        try await waitUntil(window, stage: "等待聊天网络与首行单元格") {
            let paths = Set(harness.requests.compactMap { $0.url?.path })
            guard paths.contains("/api/v1/ai/conversations"),
                  paths.contains("/api/v1/ai/conversations/capabilities"),
                  let list = self.findCollectionView(in: window) else { return false }
            return list.cellForItem(at: IndexPath(item: 0, section: 0)) != nil
        }
        let list = try XCTUnwrap(findCollectionView(in: window))
        let firstIndex = IndexPath(item: 0, section: 0)
        XCTAssertFalse(harness.requests.contains { $0.url?.path == "/api/v1/speaking-tasks" },
                       "只显示聊天页时不能提前加载任务目录")

        // iOS 16 起 SwiftUI List 由 UICollectionView 承载；走实际选中回调触发 NavigationLink，
        // 不另建一个任务页冒充导航结果。目的页发出的两个请求证明已有 SpeakingTasksView 已打开。
        let delegate = try XCTUnwrap(list.delegate)
        list.selectItem(at: firstIndex, animated: false, scrollPosition: [])
        delegate.collectionView?(list, didSelectItemAt: firstIndex)
        try await waitUntil(window, stage: "第一行点击后的口语目录请求") {
            let paths = Set(harness.requests.compactMap { $0.url?.path })
            return paths.contains("/api/v1/speaking-tasks") &&
                paths.contains("/api/v1/me/speaking-task-completions")
        }
    }

    private func findCollectionView(in view: UIView) -> UICollectionView? {
        if let list = view as? UICollectionView { return list }
        for child in view.subviews {
            if let list = findCollectionView(in: child) { return list }
        }
        return nil
    }

    private func waitUntil(_ window: UIWindow, stage: String, matches: () -> Bool) async throws {
        // 让出主线程等待 SwiftUI 更新，只在条件未满足时短暂休眠，避免固定延迟掩盖竞态。
        for _ in 0..<150 {
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("聊天入口测试超时：\(stage)")
        throw EntryTestError.timedOut
    }

    private enum EntryTestError: Error {
        case timedOut
    }
}

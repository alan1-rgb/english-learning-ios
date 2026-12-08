import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 用真实页面和固定小屏检查最终布局；网络通过现有学习夹具完成，不读取真实账号。
@MainActor
final class StudyPageLayoutTests: XCTestCase {
    func testSmallFlashcardHasNoScrollViewAndKeepsControlsInsideSafeArea() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        let (window, _) = try host(StudyView(model: model), harness: harness)
        defer { window.isHidden = true; window.rootViewController = nil }
        let controls = StudyRating.allCases.map { "study.rating.\($0.rawValue)" } +
            ["study.previous", "study.next", "study.pronunciation"]
        try await waitUntil(window) { controls.allSatisfy { self.element($0, in: window) != nil } }

        XCTAssertEqual(window.bounds.size, CGSize(width: 375, height: 667))
        XCTAssertFalse(descendants(window).contains { $0 is UIScrollView },
                       "闪卡页面不能依靠纵向滚动才能找到评分和切词操作")
        for identifier in controls { try assertVisible(identifier, in: window) }
        let pronunciation = try frame("study.pronunciation", in: window)
        XCTAssertGreaterThanOrEqual(pronunciation.width, 44)
        XCTAssertGreaterThanOrEqual(pronunciation.height, 44)
        XCTAssertNil(element("study.answer", in: window), "学习正面不能向辅助功能泄露答案")
        XCTAssertNotNil(element("study.recall", in: window))
        // 入口迁移后，学习页不能继续残留占据卡片空间的口语任务或统计大按钮。
        XCTAssertNil(element("study.speakingTasks", in: window))
        XCTAssertNil(element("study.statistics", in: window))

        model.flip()
        try await waitUntil(window) { self.element("study.answer", in: window) != nil }
        try assertVisible("study.answer", in: window)
        for identifier in controls { try assertVisible(identifier, in: window) }
        XCTAssertFalse(descendants(window).contains { $0 is UIScrollView })
    }

    func testCorrectSpellingResultKeepsSubmitVisibleOnSmallScreen() async throws {
        try await assertSpellingSubmitVisible(answer: "word-101", correct: true)
    }

    func testIncorrectSpellingResultKeepsSubmitVisibleOnSmallScreen() async throws {
        try await assertSpellingSubmitVisible(answer: "wrong", correct: false)
    }

    func testImmersionShowsAnswerAndControlsPlaybackAcrossViewLifecycle() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        var groups: [StudyLayoutPlayback] = []
        var spokenWords: [String] = []
        let pronunciation = DictionaryPronunciationModel(recorded: { word, _, _, _, _ in
            let group = StudyLayoutPlayback()
            groups.append(group)
            spokenWords.append(word.id)
            return group
        }, tts: { _, _, _, _, _ in
            XCTFail("假真人发音没有失败，不应进入合成回退")
            return StudyLayoutPlayback()
        }, notificationCenter: NotificationCenter())
        model.setImmersive(true)
        let (window, controller) = try host(
            StudyLayoutFlashcard(model: model, pronunciation: pronunciation)
                .environment(\.scenePhase, .active), harness: harness
        )
        defer { window.isHidden = true; window.rootViewController = nil }

        // 挂载前已进入沉浸，必须由 onAppear 启动播放，不能只依赖模式切换回调。
        try await waitUntil(window) { groups.count == 1 && self.element("study.answer", in: window) != nil }
        XCTAssertEqual(groups[0].playCount, 1)
        XCTAssertEqual(spokenWords, ["101"])
        XCTAssertFalse(model.isFlipped)
        try assertVisible("study.answer", in: window)

        // 测试容器保持同一个闪卡视图身份，切词走 card.id 的 onChange，检验旧音频先释放。
        await model.navigate(.next)
        try await waitUntil(window) { groups.count == 2 }
        XCTAssertEqual(spokenWords, ["101", "102"])
        XCTAssertEqual(groups[0].disposeCount, 1)
        XCTAssertEqual(groups[1].playCount, 1)

        model.setImmersive(false)
        try await waitUntil(window) {
            groups[1].disposeCount == 1 && self.element("study.recall", in: window) != nil
        }
        XCTAssertNil(element("study.answer", in: window))
        XCTAssertEqual(groups.count, 2, "退出沉浸只能停止，不能再开始一次播放")

        model.setImmersive(true)
        try await waitUntil(window) { groups.count == 3 && self.element("study.answer", in: window) != nil }
        XCTAssertEqual(groups[2].playCount, 1)
        controller.rootView = AnyView(EmptyView())
        try await waitUntil(window) { groups[2].disposeCount == 1 }
        XCTAssertFalse(pronunciation.isBusy, "离开卡片后不能继续后台播放")
    }

    private func assertSpellingSubmitVisible(answer: String, correct: Bool) async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer(answer)
        await model.checkSpelling()
        XCTAssertEqual(model.spellingCheck?.correct, correct)
        XCTAssertTrue(model.canSubmitSpelling)
        let (window, _) = try host(StudyView(model: model), harness: harness)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitUntil(window) { self.element("study.spelling.next", in: window) != nil }
        try assertVisible("study.spelling.solution", in: window)
        try assertVisible("study.spelling.next", in: window)
        XCTAssertGreaterThanOrEqual(try frame("study.spelling.next", in: window).height, 44)
        if !correct { try assertVisible("study.spelling.correction", in: window) }
    }

    private func host<Content: View>(_ content: Content, harness: NetworkTestHarness) throws
        -> (UIWindow, UIHostingController<AnyView>) {
        let store = InMemoryTokenStore(token: "study-layout-test")
        let context = SessionContext()
        let session = AuthSession(tokenStore: store, service: AuthService(client: APIClient(
            tokenStore: store, session: harness.session, baseURL: harness.baseURL,
            notificationCenter: NotificationCenter(), sessionContext: context
        )), sessionContext: context)
        let controller = UIHostingController(rootView: AnyView(content.environmentObject(session)))
        // 模拟根页已为自绘底栏扣除的空间；这里不复制或修改 RootTabView 的实现。
        controller.additionalSafeAreaInsets.bottom = 62
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return (window, controller)
    }

    private func assertVisible(_ identifier: String, in window: UIWindow,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let rect = try frame(identifier, in: window)
        let safe = try XCTUnwrap(window.rootViewController).view.safeAreaLayoutGuide.layoutFrame
        XCTAssertGreaterThan(rect.width, 0, file: file, line: line)
        XCTAssertGreaterThan(rect.height, 0, file: file, line: line)
        XCTAssertTrue(safe.insetBy(dx: -1, dy: -1).contains(rect),
                      "\(identifier) 必须完整位于安全区：元素 \(rect)，安全区 \(safe)", file: file, line: line)
    }

    private func frame(_ identifier: String, in window: UIWindow) throws -> CGRect {
        let value = try XCTUnwrap(element(identifier, in: window))
        return window.convert(value.accessibilityFrame, from: window.screen.coordinateSpace)
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func element(_ identifier: String, in window: UIWindow) -> NSObject? {
        // SwiftUI 文字可能只有虚拟辅助功能节点；短遍历同时覆盖 UIKit 子视图和虚拟子节点。
        var pending: [NSObject] = [window]
        var visited = Set<ObjectIdentifier>()
        while let item = pending.popLast() {
            guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
            if (item as? UIAccessibilityIdentification)?.accessibilityIdentifier == identifier { return item }
            if let view = item as? UIView { pending.append(contentsOf: view.subviews) }
            if let children = item.accessibilityElements {
                pending.append(contentsOf: children.compactMap { $0 as? NSObject })
            } else {
                let count = item.accessibilityElementCount()
                if count > 0 && count != NSNotFound {
                    pending.append(contentsOf: (0..<count).compactMap { item.accessibilityElement(at: $0) as? NSObject })
                }
            }
        }
        return nil
    }

    private func waitUntil(_ window: UIWindow, matches: () -> Bool) async throws {
        for _ in 0..<150 {
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("学习页未在时限内完成布局或播放状态更新")
        throw LayoutError.timedOut
    }

    private enum LayoutError: Error { case timedOut }
}

/// 保持视图身份以覆盖 onChange；生产 StudyView 的 .id 会额外通过 onDisappear/onAppear 重建卡片。
@MainActor
private struct StudyLayoutFlashcard: View {
    @ObservedObject var model: StudyModel
    let pronunciation: DictionaryPronunciationModel

    var body: some View {
        if let card = model.currentCard {
            StudyFlashcardView(card: card, word: model.word, model: model, width: 343,
                               isShowingPreviousCard: false, pronunciation: pronunciation, navigate: { _ in })
                .frame(width: 343, height: 360)
        }
    }
}

/// 假播放器只记录启动和释放，不访问扬声器或网络；调用次数用来验证视图生命周期。
@MainActor
private final class StudyLayoutPlayback: TTSPlaybackGroup {
    private(set) var playCount = 0
    private(set) var disposeCount = 0
    func play() { playCount += 1 }
    func dispose() { disposeCount += 1 }
}

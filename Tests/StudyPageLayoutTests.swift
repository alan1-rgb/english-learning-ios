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
        // 箭头嵌入卡片边缘，评分至少 64pt；不能用挪到屏幕外的旧导航行冒充紧凑布局。
        let card = try frame("study.flashcard", in: window)
        for identifier in ["study.previous", "study.next"] {
            XCTAssertTrue(card.contains(try frame(identifier, in: window)))
        }
        for rating in StudyRating.allCases {
            XCTAssertGreaterThanOrEqual(try frame("study.rating.\(rating.rawValue)", in: window).height, 64)
        }
        XCTAssertLessThanOrEqual(try frame("study.header", in: window).height, 40)
        XCTAssertLessThanOrEqual(try frame("study.modes", in: window).height, 40)
        let progressIDs = ["study.progress.learned", "study.progress.bar", "study.progress.remaining", "study.progress.scope"]
        let progressFrames = try progressIDs.map { try frame($0, in: window) }
        for (left, right) in zip(progressFrames, progressFrames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX)
            XCTAssertEqual(left.midY, right.midY, accuracy: 1, "已学数、进度条、剩余数和范围必须同行")
        }
        let pronunciation = try frame("study.pronunciation", in: window)
        XCTAssertGreaterThanOrEqual(pronunciation.width, 44)
        XCTAssertGreaterThanOrEqual(pronunciation.height, 44)
        XCTAssertNil(element("study.answer", in: window), "学习正面不能向辅助功能泄露答案")
        XCTAssertNotNil(element("study.recall", in: window))

        model.flip()
        try await waitUntil(window) { self.element("study.answer", in: window) != nil }
        try assertVisible("study.answer", in: window)
        try assertVisible("study.flip.back", in: window)
        for identifier in controls { try assertVisible(identifier, in: window) }
        XCTAssertFalse(descendants(window).contains { $0 is UIScrollView })
        model.flip()
        try await waitUntil(window) { self.element("study.answer", in: window) == nil }
        XCTAssertNotNil(element("study.recall", in: window), "翻回正面后应恢复下半区翻面入口")
    }

    func testCorrectSpellingResultKeepsSubmitVisibleOnSmallScreen() async throws {
        try await assertSpellingSubmitVisible(answer: "word-101", correct: true)
    }

    func testIncorrectSpellingResultKeepsSubmitVisibleOnSmallScreen() async throws {
        try await assertSpellingSubmitVisible(answer: "wrong", correct: false)
    }

    func testDismissingSpellingKeyboardKeepsLettersUntilLeavingCard() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        let signal = SpellingKeyboardSignal()
        let (window, controller) = try host(SpellingKeyboardFixture(model: model, signal: signal), harness: harness)
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitUntil(window) { self.descendants(window).contains { $0 is UITextField } }
        let input = try XCTUnwrap(descendants(window).compactMap { $0 as? UITextField }.first)
        signal.responder = input
        // 这里验证焦点与 Binding，不测系统键盘进程：空 inputView 避免 CI 首次键盘初始化超时。
        // 使用 UIKeyInput 的真实编辑入口；直接赋值 text + editingChanged 不保证触发 SwiftUI 绑定。
        input.inputView = UIView(frame: .zero)
        XCTAssertTrue(input.becomeFirstResponder())
        try await waitUntil(window, stage: "首次聚焦") { input.isFirstResponder }
        input.insertText("unfinished")
        try await waitUntil(window, stage: "系统编辑同步绑定") { model.answer == "unfinished" }
        // 模拟页面空白区域点击：先执行生产父页的同一焦点清除动作，再确认状态和输入保持。
        signal.dismiss()
        try await waitUntil(window, stage: "卡外点击收起焦点") { !input.isFirstResponder }
        XCTAssertEqual(model.answer, "unfinished")
        XCTAssertNotNil(element("study.spelling.letters", in: window))
        XCTAssertNil(element("study.spelling.solution", in: window), "输入过程中不能揭晓正确拼写")
        XCTAssertTrue(input.becomeFirstResponder())
        try await waitUntil(window, stage: "重新聚焦保留草稿") { input.isFirstResponder }
        XCTAssertEqual(input.text, "unfinished")
        input.resignFirstResponder()
        try await withCheckedContinuation { continuation in
            controller.rootView = AnyView(EmptyView())
            DispatchQueue.main.async { continuation.resume() }
        }
        try await waitUntil(window, stage: "离开清理未判定草稿") { model.answer.isEmpty }
        XCTAssertTrue(server.practiceBodies.isEmpty)
        XCTAssertTrue(server.spellingBodies.isEmpty)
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
        XCTAssertLessThanOrEqual(try frame("study.header", in: window).height, 40)
        XCTAssertLessThanOrEqual(try frame("study.modes", in: window).height, 40)
        // 拼写模式下分段行右侧替换为“单词中心”入口，必须完整留在安全区内且不拉高分段行。
        try assertVisible("study.wordsCenter", in: window)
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
        // 胶囊 46pt + 内部上下各 4pt + 外侧顶部 4pt；底边不再额外抬高。
        controller.additionalSafeAreaInsets.bottom = 58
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
        return value.convert(value.bounds, to: window)
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func element(_ identifier: String, in window: UIWindow) -> UIView? {
        // 与根布局测试使用相同原理：读透明 UIView 的最终坐标，避免依赖按需生成的辅助功能树。
        // 测量点在控件的 background 内，不是独立构造一套假控件，所以测到的是正式页面布局。
        descendants(window).first { $0.accessibilityIdentifier == "study.measure.\(identifier)" }
    }

    private func waitUntil(_ window: UIWindow, stage: String = "布局或播放状态更新", matches: () -> Bool) async throws {
        for _ in 0..<150 {
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        // 只输出布局标识与尺寸，失败日志能区分未挂载、零尺寸和越界，不记录用户内容。
        for view in descendants(window) where view.accessibilityIdentifier?.hasPrefix("study.measure.") == true {
            print("学习布局 \(view.accessibilityIdentifier ?? "")：\(view.convert(view.bounds, to: window))")
        }
        XCTFail("学习页未在时限内完成：\(stage)")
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

/// 模拟父页的卡外点击信号，不修改拼写模型；真实卡片负责把信号转换为收起键盘。
@MainActor
private final class SpellingKeyboardSignal: ObservableObject {
    @Published var value = 0
    weak var responder: UIResponder?

    func dismiss() {
        // UIKit 通过当前 first responder 广播与应用「点击卡外」相同的收起请求。
        value += 1
        responder?.resignFirstResponder()
    }
}

@MainActor
private struct SpellingKeyboardFixture: View {
    @ObservedObject var model: StudyModel
    @ObservedObject var signal: SpellingKeyboardSignal

    var body: some View {
        SpellingCardView(model: model, dismissKeyboardSignal: signal.value)
            .frame(width: 343, height: 400)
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

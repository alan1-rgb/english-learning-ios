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
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context))
        await model.loadIfNeeded()
        let (window, controller) = try host(StudyView(model: model), harness: harness, context: context)
        defer { context.advance(); window.isHidden = true; window.rootViewController = nil }

        let frontControls = [
            "study.word", "study.pronunciation", "study.favorite",
            "study.card.scope", "study.card.index",
            "study.previous", "study.next", "study.recall"
        ]
        try await waitUntil(window, stage: "闪卡正面就位") {
            frontControls.allSatisfy { self.element($0, in: window) != nil }
        }

        XCTAssertEqual(window.bounds.size, CGSize(width: 375, height: 667))
        for identifier in frontControls { try assertVisible(identifier, in: window) }

        // 闪卡正面不展示四档评分按钮，避免未回忆前误点；同时正面绝不创建答案节点。
        for rating in StudyRating.allCases {
            XCTAssertNil(element("study.rating.\(rating.rawValue)", in: window),
                         "闪卡正面不应提前展示评分按钮")
        }
        XCTAssertNil(element("study.answer", in: window), "学习正面不能向辅助功能泄露答案")

        // 允许卡片内部 ScrollView 承接超长释义，但外层主框架不得依赖页面级纵向滚动。
        let card = try frame("study.flashcard", in: window)
        assertOnlyInnerCardScrollViews(cardFrame: card, in: window)

        // 顶行信息与底行切词/翻面按钮均应完整留在卡片壳内，且核心图标保持 44pt 触控区。
        for identifier in ["study.card.scope", "study.card.index", "study.favorite",
                           "study.previous", "study.recall", "study.next"] {
            XCTAssertTrue(card.insetBy(dx: -1, dy: -1).contains(try frame(identifier, in: window)),
                          "\(identifier) 必须位于卡片外壳内部")
        }
        let favoriteFrame = try frame("study.favorite", in: window)
        XCTAssertGreaterThanOrEqual(favoriteFrame.width, 44)
        XCTAssertGreaterThanOrEqual(favoriteFrame.height, 44)

        // 顶栏与模式行升级为原型 44pt 触控高度，同时保持紧凑不挤压卡面。
        let headerFrame = try frame("study.header", in: window)
        XCTAssertGreaterThanOrEqual(headerFrame.height, 44)
        XCTAssertLessThanOrEqual(headerFrame.height, 52)
        XCTAssertLessThanOrEqual(try frame("study.modes", in: window).height, 52)

        let progressIDs = ["study.progress.learned", "study.progress.bar", "study.progress.remaining", "study.progress.scope"]
        let progressFrames = try progressIDs.map { try frame($0, in: window) }
        for (left, right) in zip(progressFrames, progressFrames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX + 1)
            XCTAssertEqual(left.midY, right.midY, accuracy: 2, "已学、进度条、剩余和范围必须同行")
        }

        let pronunciation = try frame("study.pronunciation", in: window)
        XCTAssertGreaterThanOrEqual(pronunciation.width, 44)
        XCTAssertGreaterThanOrEqual(pronunciation.height, 44)

        // 翻面后：保留单词标题与音标，展开中文释义、英文释义块、完整释义入口，并在卡外下方出现 4 档评分。
        model.flip()
        let ratingIDs = StudyRating.allCases.map { "study.rating.\($0.rawValue)" }
        let backControls = ratingIDs + [
            "study.word", "study.pronunciation", "study.answer",
            "study.definition.block", "study.definition.open",
            "study.flip.back", "study.previous", "study.next"
        ]
        try await waitUntil(window, stage: "闪卡背面与四档评分就位") {
            backControls.allSatisfy { self.element($0, in: window) != nil }
        }
        for identifier in backControls { try assertVisible(identifier, in: window) }
        for rating in StudyRating.allCases {
            XCTAssertGreaterThanOrEqual(try frame("study.rating.\(rating.rawValue)", in: window).height, 67,
                                        "常规字号评分按钮应达到原型 67pt 最小高度")
        }
        assertOnlyInnerCardScrollViews(cardFrame: try frame("study.flashcard", in: window), in: window)

        // 翻回正面后应隐藏答案与评分区，并恢复底行翻面按钮。
        model.flip()
        try await waitUntil(window, stage: "翻回闪卡正面") {
            self.element("study.answer", in: window) == nil &&
                self.element("study.recall", in: window) != nil &&
                self.element("study.rating.Good", in: window) == nil
        }
        await tearDownHost(window, controller: controller, context: context)
    }

    func testAccessibilityLargeTypeUsesTwoByTwoRatingGridInsideSafeArea() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context))
        await model.loadIfNeeded()
        model.flip()

        let (window, controller) = try host(
            StudyView(model: model).environment(\.dynamicTypeSize, .accessibility3),
            harness: harness,
            context: context
        )
        defer { context.advance(); window.isHidden = true; window.rootViewController = nil }

        let ratingIDs = StudyRating.allCases.map { "study.rating.\($0.rawValue)" }
        try await waitUntil(window, stage: "辅助大字号 2x2 评分区就位") {
            ratingIDs.allSatisfy { self.element($0, in: window) != nil }
        }

        let again = try frame("study.rating.Again", in: window)
        let hard = try frame("study.rating.Hard", in: window)
        let good = try frame("study.rating.Good", in: window)
        let easy = try frame("study.rating.Easy", in: window)

        for identifier in ratingIDs {
            try assertVisible(identifier, in: window)
            XCTAssertGreaterThanOrEqual(try frame(identifier, in: window).height, 48)
        }
        // 第一行：重来 + 困难；第二行：良好 + 简单。
        XCTAssertEqual(again.midY, hard.midY, accuracy: 2, "大字号下重来与困难应位于第一行")
        XCTAssertLessThanOrEqual(again.maxX, hard.minX + 1)
        XCTAssertEqual(good.midY, easy.midY, accuracy: 2, "大字号下良好与简单应位于第二行")
        XCTAssertLessThanOrEqual(good.maxX, easy.minX + 1)
        XCTAssertLessThanOrEqual(again.maxY, good.minY + 1, "第二行评分按钮必须位于第一行下方")
        await tearDownHost(window, controller: controller, context: context)
    }

    func testCorrectSpellingResultKeepsSubmitVisibleOnSmallScreen() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context))
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("word-101")
        await model.checkSpelling()
        XCTAssertEqual(model.spellingCheck?.correct, true)
        XCTAssertTrue(model.canSubmitSpelling)

        let (window, controller) = try host(StudyView(model: model), harness: harness, context: context)
        defer { context.advance(); window.isHidden = true; window.rootViewController = nil }

        let ratingIDs = model.shownSpellingRatings.map { "study.spelling.rating.\($0.rawValue)" }
        try await waitUntil(window, stage: "拼写首答正确卡外三档评分就位") {
            ratingIDs.allSatisfy { self.element($0, in: window) != nil }
                && self.element("study.spelling.solution", in: window) != nil
        }

        XCTAssertLessThanOrEqual(try frame("study.header", in: window).height, 52)
        XCTAssertLessThanOrEqual(try frame("study.modes", in: window).height, 52)
        try assertVisible("study.wordsCenter", in: window)
        try assertVisible("study.spelling.solution", in: window)
        // 首答正确严格遵循后端协议：卡外只提供困难/良好/简单三档，不出现 Again。
        XCTAssertNil(element("study.spelling.rating.Again", in: window))
        let card = try frame("study.spelling.card", in: window)
        for identifier in ratingIDs {
            try assertVisible(identifier, in: window)
            let rect = try frame(identifier, in: window)
            XCTAssertGreaterThanOrEqual(rect.height, 67)
            XCTAssertGreaterThanOrEqual(rect.minY, card.maxY - 1, "拼写评分区应位于卡片外部下方")
        }
        await tearDownHost(window, controller: controller, context: context)
    }

    func testIncorrectSpellingResultKeepsSubmitVisibleOnSmallScreen() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context))
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("wrong")
        await model.checkSpelling()
        XCTAssertEqual(model.spellingCheck?.correct, false)
        XCTAssertTrue(model.canSubmitSpelling)

        let (window, controller) = try host(StudyView(model: model), harness: harness, context: context)
        defer { context.advance(); window.isHidden = true; window.rootViewController = nil }
        try await waitUntil(window, stage: "拼写首答错误反馈与卡外提交按钮就位") {
            self.element("study.spelling.next", in: window) != nil
                && self.element("study.spelling.correction", in: window) != nil
        }

        XCTAssertLessThanOrEqual(try frame("study.header", in: window).height, 52)
        XCTAssertLessThanOrEqual(try frame("study.modes", in: window).height, 52)
        try assertVisible("study.wordsCenter", in: window)
        try assertVisible("study.spelling.solution", in: window)
        try assertVisible("study.spelling.correction", in: window)
        try assertVisible("study.spelling.next", in: window)
        let card = try frame("study.spelling.card", in: window)
        let nextButton = try frame("study.spelling.next", in: window)
        XCTAssertGreaterThanOrEqual(nextButton.height, 44)
        XCTAssertGreaterThanOrEqual(nextButton.minY, card.maxY - 1, "重来提交按钮应位于卡片外部下方")
        await tearDownHost(window, controller: controller, context: context)
    }

    func testCardFavoriteLoadsAndTogglesNotebookState() async throws {
        let server = try StudyMockServer()
        server.favoriteWordIDs = ["101"]
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context))
        await model.loadIfNeeded()

        let (window, controller) = try host(StudyView(model: model), harness: harness, context: context)
        defer { context.advance(); window.isHidden = true; window.rootViewController = nil }
        try await waitUntil(window, stage: "卡片收藏按钮挂载并读取生词本状态") {
            self.element("study.favorite", in: window) != nil
                && harness.requests.contains { $0.url?.path == "/api/v1/me/words" }
        }
        try assertVisible("study.favorite", in: window)

        // 直接通过卡片收藏按钮复用的 DictionaryNotebookStateModel 校验读取与切换接口契约。
        let favoriteModel = DictionaryNotebookStateModel(wordID: "101", service: model.dictionaryService)
        await favoriteModel.load()
        XCTAssertTrue(favoriteModel.hasLoaded)
        XCTAssertTrue(favoriteModel.favorite)

        await favoriteModel.toggleFavorite()
        XCTAssertFalse(favoriteModel.favorite)
        XCTAssertEqual(server.favoriteUpdates.last?.wordId, "101")
        XCTAssertEqual(server.favoriteUpdates.last?.favorite, false)

        await favoriteModel.toggleFavorite()
        XCTAssertTrue(favoriteModel.favorite)
        XCTAssertEqual(server.favoriteUpdates.last?.favorite, true)
        await tearDownHost(window, controller: controller, context: context)
    }

    func testDismissingSpellingKeyboardKeepsLettersUntilLeavingCard() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context))
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        let signal = SpellingKeyboardSignal()
        let (window, controller) = try host(
            SpellingKeyboardFixture(model: model, signal: signal),
            harness: harness,
            context: context
        )
        defer { context.advance(); window.isHidden = true; window.rootViewController = nil }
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
        XCTAssertNotNil(element("study.spelling.answer", in: window))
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
        await tearDownHost(window, controller: controller, context: context)
    }

    func testImmersionShowsAnswerAndControlsPlaybackAcrossViewLifecycle() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context))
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
                .environment(\.scenePhase, .active),
            harness: harness,
            context: context
        )
        defer { context.advance(); window.isHidden = true; window.rootViewController = nil }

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
        // 退出沉浸时，释义区块通过 0.30s 淡出动画卸载；必须等待底层测量 UIView 真正移出视图树后再断言。
        try await waitUntil(window, stage: "退出沉浸停播并卸载答案视图") {
            groups[1].disposeCount == 1
                && self.element("study.recall", in: window) != nil
                && self.element("study.answer", in: window) == nil
        }
        XCTAssertNil(element("study.answer", in: window))
        XCTAssertEqual(groups.count, 2, "退出沉浸只能停止，不能再开始一次播放")

        model.setImmersive(true)
        try await waitUntil(window) { groups.count == 3 && self.element("study.answer", in: window) != nil }
        XCTAssertEqual(groups[2].playCount, 1)
        controller.rootView = AnyView(EmptyView())
        try await waitUntil(window) { groups[2].disposeCount == 1 }
        XCTAssertFalse(pronunciation.isBusy, "离开卡片后不能继续后台播放")
        await tearDownHost(window, controller: controller, context: context)
    }

    private func assertOnlyInnerCardScrollViews(cardFrame: CGRect, in window: UIWindow,
                                                file: StaticString = #filePath, line: UInt = #line) {
        for scrollView in descendants(window).compactMap({ $0 as? UIScrollView }) {
            let scrollFrame = scrollView.convert(scrollView.bounds, to: window)
            XCTAssertTrue(cardFrame.insetBy(dx: -2, dy: -2).contains(scrollFrame),
                          "页面只允许卡片内部独立滚动，外层不得滚动：scroll=\(scrollFrame)，card=\(cardFrame)",
                          file: file, line: line)
        }
    }

    private func host<Content: View>(_ content: Content, harness: NetworkTestHarness,
                                     context: SessionContext = SessionContext()) throws
        -> (UIWindow, UIHostingController<AnyView>) {
        let store = InMemoryTokenStore(token: "study-layout-test")
        let session = AuthSession(tokenStore: store, service: AuthService(client: APIClient(
            tokenStore: store, session: harness.session, baseURL: harness.baseURL,
            notificationCenter: NotificationCenter(), sessionContext: context
        )), sessionContext: context)
        let controller = UIHostingController(rootView: AnyView(content.environmentObject(session)))
        // 模拟根页已为自绘底栏扣除的空间（按最新 CapsuleTabBar：项高 50 + 上下内边距各 5 + 顶外距 5 = 65pt）。
        controller.additionalSafeAreaInsets.bottom = 65
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        return (window, controller)
    }

    /// 在测试函数退出（销毁 NetworkTestHarness 并调用 URLSession.invalidateAndCancel）之前安全拆掉宿主视图：
    /// 1) 推进 SessionContext 代次，令所有仍绑在旧会话上的 Notebook/Dictionary 请求立即抛 CancellationError；
    /// 2) 替换根视图为 EmptyView 并卸载窗口，触发 StudyCardFavoriteButton.onDisappear 同步取消后台任务；
    /// 3) 短暂让出执行权等待已进入临界区的请求退出，彻底杜绝 "Task created in a session that has been invalidated"。
    private func tearDownHost(_ window: UIWindow, controller: UIHostingController<AnyView>,
                              context: SessionContext) async {
        context.advance()
        controller.rootView = AnyView(EmptyView())
        window.layoutIfNeeded()
        window.isHidden = true
        window.rootViewController = nil
        try? await Task.sleep(nanoseconds: 50_000_000)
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

import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 挂载阅读页实际使用的面板及内容，观察请求、取消和切句是否保持同步。
/// 网络使用进程内 URLProtocol；不访问真实 AI、账号或扬声器。本文件需要 iOS XCTest 宿主运行。
@MainActor
final class LessonSentenceSheetsTests: XCTestCase {
    func testExamplesSheetAutomaticallyLoadsCachedResultInReaderPanel() async throws {
        try await assertAutomaticExamples(cached: true)
    }

    func testExamplesSheetAutomaticallyLoadsFreshResultInReaderPanel() async throws {
        try await assertAutomaticExamples(cached: false)
    }

    func testFailedAutomaticRequestStaysOpenAndRequiresExplicitRetry() async throws {
        let script = SentenceSheetsHTTP([
            MockHTTPResponse(statusCode: 503), sentenceSheetsExamples(cached: true)
        ])
        let harness = try NetworkTestHarness(handler: script.handle)
        let examples = makeExamples(harness)
        let explanation = unusedExplanation()
        await examples.refreshCapability()
        let target = sentenceTarget()
        let (window, _) = try host(examples, explanation, harness: harness)
        examples.open(target)

        try await waitUntil("自动请求失败后显示错误", in: window) {
            examples.generationError != nil && !examples.isGenerating && self.presentedPanel(window) != nil
        }
        let presented = try XCTUnwrap(presentedPanel(window))
        XCTAssertEqual(examples.target, target, "失败后必须保留当前句，用户才能原地重试")
        XCTAssertNil(examples.response)
        XCTAssertTrue(examples.canGenerate)
        XCTAssertEqual(examples.generateTitle, "重试获取例句")

        // 明确模拟 SwiftUI 重新执行自动任务。用请求数断言“不循环”，不以等待一段时间没有变化作为证据。
        await examples.generateIfNeeded(for: target)
        await examples.generateIfNeeded(for: target)
        XCTAssertEqual(exampleRequests(harness).count, 1, "已有失败时自动入口不能再次 POST")
        XCTAssertTrue(presentedPanel(window) === presented, "错误状态更新不应关闭再重开 sheet")

        // 这是重试按钮调用的生产方法；自动任务与用户明确重试必须具有不同的行为。
        await examples.generate()
        XCTAssertNil(examples.generationError)
        XCTAssertEqual(examples.response?.status, "ready")
        XCTAssertEqual(examples.response?.cached, true)
        let requests = exampleRequests(harness)
        XCTAssertEqual(requests.count, 2)
        for request in requests { try assertSentenceSource(request, version: 4, index: 0) }
        examples.close()
        try await waitUntil("失败重试测试的 面板 已关闭", in: window) {
            self.presentedPanel(window) == nil
        }
    }

    func testDismissingPendingExamplesCancelsRequestAndReopeningAutomaticallyFetchesAgain() async throws {
        let started = expectation(description: "sheet 自动发起的例句请求已经开始")
        let stopped = expectation(description: "关闭 面板 后挂起的网络请求被取消")
        let script = SentenceSheetsHTTP([
            MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() }),
            sentenceSheetsExamples(cached: false)
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let examples = makeExamples(harness)
        await examples.refreshCapability()
        let target = sentenceTarget()
        let (window, fixture) = try host(examples, unusedExplanation(), harness: harness)
        examples.open(target)
        // 先等待 UIKit 完成呈现，再等待网络事件；模拟器首次挂载和动画耗时不应算进请求的 3 秒预算。
        // 请求仍必须由生产 面板 的 task 自动发起，测试不会手动调用 generate 绕过界面接线。
        try await waitUntil("挂起请求对应的例句 面板 已呈现", in: window) {
            self.presentedPanel(window) != nil
        }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertTrue(examples.isGenerating)
        await examples.generateIfNeeded(for: target)
        XCTAssertEqual(exampleRequests(harness).count, 1, "正在请求时重复 task 不能创建第二条连接")

        // 使用和关闭按钮相同的回调，确保挂起的连接收到取消事件。
        fixture.close()
        await fulfillment(of: [stopped], timeout: 3)
        try await waitUntil("面板关闭已清空例句目标", in: window) {
            examples.target == nil && self.presentedPanel(window) == nil
        }
        XCTAssertFalse(examples.isGenerating)
        XCTAssertNil(examples.response)
        XCTAssertNil(examples.generationError, "主动关闭不是请求失败")

        // 再次打开同一句也必须自动请求；上次关闭不能留下阻止新任务的 busy、错误或结果状态。
        examples.open(target)
        try await waitUntil("重新打开后自动取得例句", in: window) {
            examples.response?.status == "ready" && self.presentedPanel(window) != nil
        }
        XCTAssertEqual(examples.target, target)
        let requests = exampleRequests(harness)
        XCTAssertEqual(requests.count, 2)
        for request in requests { try assertSentenceSource(request, version: 4, index: 0) }
        examples.close()
        try await waitUntil("重新打开的 面板 已关闭", in: window) {
            self.presentedPanel(window) == nil
        }
    }

    func testChangingTargetWhileSheetIsOpenCancelsOldTaskAndAutomaticallyLoadsNewSentence() async throws {
        let started = expectation(description: "旧句子的自动请求开始")
        let stopped = expectation(description: "切句取消旧连接")
        let script = SentenceSheetsHTTP([
            MockHTTPResponse(keepsConnectionOpen: true, onStop: { stopped.fulfill() }),
            sentenceSheetsExamples(cached: false)
        ])
        let harness = try NetworkTestHarness { request in
            let response = try script.handle(request)
            if response.keepsConnectionOpen { started.fulfill() }
            return response
        }
        let examples = makeExamples(harness)
        await examples.refreshCapability()
        let oldTarget = sentenceTarget()
        let newTarget = sentenceTarget(version: 5, index: 1)
        let (window, _) = try host(examples, unusedExplanation(), harness: harness)
        examples.open(oldTarget)
        // 把“视图已经呈现”和“自动请求已经开始”分成两个可观察条件，避免冷启动挤占网络等待时间。
        // 仍检查原请求开始、被取消和新句请求的完整链路，不跳过任何请求生命周期断言。
        try await waitUntil("切句前 面板 已呈现", in: window) {
            self.presentedPanel(window) != nil
        }
        await fulfillment(of: [started], timeout: 3)

        // 不先关闭 面板，直接改变生产模型目标，覆盖 .task(id: target) 的重新执行。
        examples.open(newTarget)
        try await waitUntil("新版第二句已经自动取得结果", in: window) {
            examples.target == newTarget && examples.response?.status == "ready" && !examples.isGenerating
        }
        await fulfillment(of: [stopped], timeout: 3)
        // 旧视图捕获的 target 即使稍后再次执行，也不能清掉新结果或针对新句子多发请求。
        await examples.generateIfNeeded(for: oldTarget)
        XCTAssertEqual(examples.target, newTarget)
        XCTAssertEqual(examples.response?.examples.first?.text, "We learn together.")
        XCTAssertNil(examples.generationError)
        XCTAssertFalse(examples.isGenerating)
        let requests = exampleRequests(harness)
        XCTAssertEqual(requests.count, 2)
        try assertSentenceSource(try XCTUnwrap(requests.first), version: 4, index: 0)
        try assertSentenceSource(try XCTUnwrap(requests.last), version: 5, index: 1)
        examples.close()
        try await waitUntil("切句测试的 面板 已关闭", in: window) {
            self.presentedPanel(window) == nil
        }
    }

    func testAutomaticEntryIgnoresStaleTargetBeforeNewRequestAndDoesNotLoopOnBusinessResponse() async throws {
        let script = SentenceSheetsHTTP([sentenceSheetsJSON(
            #"{"status":"busy","message":"请稍后重试","examples":[],"cached":false}"#
        )])
        let harness = try NetworkTestHarness(handler: script.handle)
        let examples = makeExamples(harness)
        defer { examples.close() }
        await examples.refreshCapability()
        let oldTarget = sentenceTarget()
        let newTarget = sentenceTarget(index: 1)
        examples.open(oldTarget)
        examples.open(newTarget)
        XCTAssertTrue(exampleRequests(harness).isEmpty, "open 只设目标，词典入口仍要等用户确认")

        // 新目标尚无结果时尤其需要校验传入的身份，否则旧 task 会错误地替新目标发起生成。
        await examples.generateIfNeeded(for: oldTarget)
        XCTAssertTrue(exampleRequests(harness).isEmpty)
        XCTAssertEqual(examples.target, newTarget)
        await examples.generateIfNeeded(for: newTarget)
        XCTAssertEqual(examples.response?.status, "busy")
        XCTAssertNil(examples.generationError, "业务 busy 是合法响应，不是传输错误")
        await examples.generateIfNeeded(for: newTarget)
        XCTAssertEqual(exampleRequests(harness).count, 1, "非 ready 业务结果也必须等待显式重试")
        examples.close()
        await examples.generateIfNeeded(for: newTarget)
        XCTAssertEqual(exampleRequests(harness).count, 1, "关闭后迟到的 task 不能恢复请求")
    }

    func testExplanationPanelCloseCancelsPendingStream() async throws {
        let script = SentenceSheetsHTTP([])
        let harness = try NetworkTestHarness(handler: script.handle)
        let examples = makeExamples(harness)
        let first = SentenceSheetsStream()
        let second = SentenceSheetsStream()
        var targets: [LessonExplanationTarget] = []
        let explanation = LessonExplanationModel { target in
            targets.append(target)
            return targets.count == 1 ? first.connection : second.connection
        }
        let target = explanationTarget()
        let (window, fixture) = try host(examples, explanation, harness: harness)
        explanation.open(target)
        try await waitUntil("详解 面板 已呈现", in: window) {
            self.presentedPanel(window) != nil
        }
        XCTAssertTrue(explanation.isGenerating)
        XCTAssertEqual(targets, [target], "结果视图出现时不能重复启动 open 已发起的 SSE")

        fixture.close()
        try await waitUntil("面板关闭已取消详解流", in: window) {
            explanation.target == nil && first.cancelled && self.presentedPanel(window) == nil
        }
        XCTAssertFalse(explanation.isGenerating)
        XCTAssertNil(explanation.content)
        XCTAssertNil(explanation.errorMessage)
        XCTAssertTrue(explanation.preview.isEmpty)

        explanation.open(target)
        second.complete()
        try await waitUntil("重开详解后结果可见", in: window) {
            explanation.content?.status == "ready" && self.presentedPanel(window) != nil
        }
        XCTAssertEqual(targets, [target, target])
        XCTAssertEqual(explanation.content?.explanation?.structure, "主谓结构。")
        XCTAssertEqual(explanation.content?.cached, true)
        explanation.close()
        try await waitUntil("详解结果关闭后面板 消失", in: window) {
            self.presentedPanel(window) == nil
        }
    }

    func testStarAndWordStopTTSAndPracticeKeepsReaderPosition() async throws {
        let script = SentenceSheetsHTTP([sentenceSheetsExamples(cached: true)])
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/lessons/10":
                return sentenceSheetsJSON(sentenceSheetsLesson)
            case "/api/v1/lessons/10/media", "/api/v1/me/lessons/10/progress":
                return MockHTTPResponse(statusCode: 204)
            case "/api/v1/ai/grammar-explanations/stream":
                return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], chunks: [
                    Data("event: result\ndata: \(sentenceSheetsExplanationResult)\n\n".utf8)
                ])
            default:
                return try script.handle(request)
            }
        }
        var groups: [SentenceSheetsPlayback] = []
        let reading = TTSReadingModel(status: { true }, prepare: { _, started, _, _ in
            let group = SentenceSheetsPlayback(started: started)
            groups.append(group)
            return group
        })
        let service = lessonsTestService(harness)
        let lessonModel = LessonModel(lessonId: "10", service: service, reading: reading)
        // 退出会异步补存进度，保留网络夹具直至保存队列完成，避免测试结束后才出现未注册请求。
        addTeardownBlock { @MainActor in
            lessonModel.deactivate()
            await service.progressSaver(lessonId: "10").flush()
            withExtendedLifetime(harness) {}
        }
        await lessonModel.activate()
        let lesson = try XCTUnwrap(lessonModel.lesson)
        await reading.refreshCapability()
        await lessonModel.examples.refreshCapability()
        reading.read(sentences: [(index: 0, text: "First.")], lookAhead: false)
        XCTAssertTrue(reading.isReading)
        let index = lessonModel.currentSentenceIndex
        let position = lessonModel.positionMs
        let group = try XCTUnwrap(groups.first)
        let panels = LessonReaderPanels()
        let star = LessonSentencePracticeButton(index: 1, current: false) {
            panels.practice(1, model: lessonModel)
        }
        // 测试生产按钮标签在两种状态和辅助大字号下的实际尺寸，不能只看图标宽度。
        for current in [false, true] {
            let button = LessonSentencePracticeButton(index: 1, current: current, action: star.action)
            let size = UIHostingController(rootView: button.dynamicTypeSize(.accessibility3))
                .sizeThatFits(in: CGSize(width: 320, height: 200))
            XCTAssertEqual(size.width, 44, accuracy: 0.5)
            XCTAssertEqual(size.height, 44, accuracy: 0.5)
        }
        star.action()
        XCTAssertFalse(reading.isReading)
        XCTAssertTrue(group.disposed)
        XCTAssertNil(reading.currentSentenceIndex)
        XCTAssertEqual(panels.title, "第 2 句 · 单句练习")
        XCTAssertEqual(panels.actions.selectedTab, .examples)
        var dictations = 0
        let content = LessonPracticeContent(model: lessonModel, panels: panels, lesson: lesson, index: 1,
                                            service: service, language: .bilingual, dictate: { dictations += 1 })
        let window = try makeWindow(AnyView(content))
        defer { window.isHidden = true; window.rootViewController = nil }
        try await waitUntil("例句结果已经自动加载", in: window) { lessonModel.examples.response != nil }
        XCTAssertEqual(lessonModel.examples.target, sentenceTarget(index: 1))
        XCTAssertEqual(exampleRequests(harness).count, 1)
        panels.select(.dictation, model: lessonModel)
        XCTAssertEqual(dictations, 0, "切到听写不能自动进入听写页")
        XCTAssertNil(lessonModel.examples.target)
        panels.select(.explanation, model: lessonModel)
        try await waitUntil("详解结果已经自动加载", in: window) { lessonModel.explanation.content != nil }
        XCTAssertEqual(lessonModel.explanation.target?.sentenceIndex, 1)
        // 在同一次主线程操作中验证跟读目标与关闭，不触发麦克风权限或真实录音。
        panels.select(.speaking, model: lessonModel)
        XCTAssertNil(lessonModel.explanation.target)
        XCTAssertEqual(lessonModel.speaking.target?.sentenceIndex, 1)
        panels.close(model: lessonModel)
        XCTAssertNil(lessonModel.speaking.target)
        XCTAssertNil(panels.active)
        XCTAssertNil(panels.index)
        XCTAssertEqual(panels.actions.selectedTab, .examples)
        window.isHidden = true
        window.rootViewController = nil

        reading.read(sentences: [(index: 0, text: "First.")], lookAhead: false)
        XCTAssertTrue(reading.isReading)
        let word = try XCTUnwrap(LessonLookupWord.words(in: lesson.sentences[1].text).first)
        let selection = LessonLookupSelection(sentenceIndex: 1, word: word)
        panels.lookUp(selection, model: lessonModel)
        XCTAssertEqual(panels.lookup, selection)
        XCTAssertFalse(reading.isReading)
        XCTAssertTrue(try XCTUnwrap(groups.last).disposed)
        panels.close(model: lessonModel)
        XCTAssertEqual(lessonModel.currentSentenceIndex, index)
        XCTAssertEqual(lessonModel.positionMs, position)
        XCTAssertEqual(groups.count, 2, "关闭后不能自动恢复朗读")
    }

    private func assertAutomaticExamples(cached: Bool) async throws {
        let script = SentenceSheetsHTTP([sentenceSheetsExamples(cached: cached)])
        let harness = try NetworkTestHarness(handler: script.handle)
        let examples = makeExamples(harness)
        await examples.refreshCapability()
        let target = sentenceTarget()
        examples.open(target)
        XCTAssertTrue(exampleRequests(harness).isEmpty, "尚未挂载 面板 时 open 不得自行请求")
        var readCallbacks = 0
        let (window, _) = try host(examples, unusedExplanation(), harness: harness,
                                            onWillRead: { readCallbacks += 1 })
        // 只打开目标，没有调用 generate；结果只能来自生产内容视图 中的自动任务。
        try await waitUntil("例句 面板 自动请求完成", in: window) {
            examples.response != nil && !examples.isGenerating && self.presentedPanel(window) != nil
        }
        let response = try XCTUnwrap(examples.response)
        XCTAssertEqual(response.status, "ready")
        XCTAssertEqual(response.cached, cached)
        XCTAssertEqual(response.cacheNotice, cached ? "已使用缓存，没有重复调用" : nil)
        XCTAssertEqual(response.examples, [AIExample(text: "We learn together.", translation: "我们一起学习。")])
        XCTAssertEqual(readCallbacks, 0, "展示结果不能调用只属于朗读按钮的音频切换回调")
        await examples.generateIfNeeded(for: target)
        let requests = exampleRequests(harness)
        XCTAssertEqual(requests.count, 1, "已有结果时重新执行 task 不能重复获取")
        try assertSentenceSource(try XCTUnwrap(requests.first), version: 4, index: 0)
        examples.close()
        try await waitUntil("模型关闭后例句 面板 消失", in: window) {
            self.presentedPanel(window) == nil
        }
        XCTAssertEqual(readCallbacks, 0)
    }

    private func makeExamples(_ harness: NetworkTestHarness) -> ExamplesModel {
        // 例句朗读能力与本组测试的请求生命周期无关，使用确定的关闭状态避免真实音频准备。
        let reading = TTSReadingModel(status: { false }, prepare: { _, _, _, _ in
            XCTFail("没有点击朗读按钮，不应准备例句音频")
            return SentenceSheetsPlayback(started: {})
        })
        return ExamplesModel(service: examplesTestService(harness), reading: reading)
    }

    private func unusedExplanation() -> LessonExplanationModel {
        LessonExplanationModel { _ in
            XCTFail("只打开例句时不应发起详解请求")
            throw URLError(.badServerResponse)
        }
    }

    private func sentenceTarget(version: Int = 4, index: Int = 0) -> ExamplesTarget {
        .sentence(lessonId: "10", contentVersion: version, sentenceIndex: index)
    }

    private func explanationTarget() -> LessonExplanationTarget {
        let sentence = LessonSentence(text: "First.", translation: "第一句。", startMs: nil, endMs: nil)
        let lesson = LessonDetail(id: "10", courseId: "7", title: "课文", version: 4,
                                  sentences: [sentence], progress: nil)
        return LessonExplanationTarget(lesson: lesson, index: 0)
    }

    private func exampleRequests(_ harness: NetworkTestHarness) -> [URLRequest] {
        harness.requests.filter { $0.url?.path == "/api/v1/ai/examples" }
    }

    private func assertSentenceSource(_ request: URLRequest, version: Int, index: Int,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(request.httpMethod, "POST", file: file, line: line)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestBodyData(request)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), Set(["lessonId", "contentVersion", "sentenceIndex"]), file: file, line: line)
        XCTAssertEqual(body["lessonId"] as? String, "10", file: file, line: line)
        XCTAssertEqual(body["contentVersion"] as? Int, version, file: file, line: line)
        XCTAssertEqual(body["sentenceIndex"] as? Int, index, file: file, line: line)
    }

    private func host(_ examples: ExamplesModel, _ explanation: LessonExplanationModel,
                      harness: NetworkTestHarness, onWillRead: @escaping () -> Void = {}) throws
        -> (UIWindow, PanelFixture) {
        // 仅为独立的网络脚本提供目标，自动请求仍由生产 LessonExamplesContent 的 task 发起。
        let fixture = PanelFixture(examples: examples, explanation: explanation, onWillRead: onWillRead)
        let window = try makeWindow(AnyView(fixture))
        addTeardownBlock { @MainActor in
            fixture.close()
            window.isHidden = true
            window.rootViewController = nil
            withExtendedLifetime(harness) {}
        }
        return (window, fixture)
    }

    private func makeWindow(_ content: AnyView) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
        window.rootViewController = UIHostingController(rootView: content)
        window.makeKeyAndVisible()
        return window
    }

    // 通过测试内容里的透明测量点判断面板是否真正挂载，不依赖私有 SwiftUI 类名。
    private func presentedPanel(_ window: UIWindow) -> UIView? {
        func find(_ view: UIView) -> UIView? {
            if view is PanelProbe.Marker, view.bounds.width > 0 { return view }
            for child in view.subviews {
                if let marker = find(child) { return marker }
            }
            return nil
        }
        return find(window)
    }

    @MainActor
    private struct PanelFixture: View {
        @ObservedObject var examples: ExamplesModel
        @ObservedObject var explanation: LessonExplanationModel
        let onWillRead: () -> Void

        var body: some View {
            if examples.target != nil || explanation.target != nil {
                LessonPanelFrame(title: "单句练习", selectionRect: .zero, close: close, reveal: { _ in }) {
                    if let target = examples.target {
                        LessonExamplesContent(model: examples, target: target, language: .bilingual, onWillRead: onWillRead)
                    } else {
                        LessonExplanationView(model: explanation)
                    }
                    PanelProbe().frame(height: 1).allowsHitTesting(false)
                }
            }
        }

        func close() {
            examples.close()
            explanation.close()
        }
    }

    private struct PanelProbe: UIViewRepresentable {
        final class Marker: UIView {}
        func makeUIView(context: Context) -> Marker { Marker() }
        func updateUIView(_ uiView: Marker, context: Context) {}
    }

    private func waitUntil(_ message: String, in window: UIWindow,
                           file: StaticString = #filePath, line: UInt = #line,
                           matches: () -> Bool) async throws {
        // 等待可观察的结果而非固定延时；短暂让出主线程，使 SwiftUI、UIKit 动画和网络回调能够继续运行。
        for _ in 0..<200 {
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待超时：\(message)", file: file, line: line)
        throw SheetTestError.timedOut
    }

    private enum SheetTestError: Error { case timedOut }
}

/// 只给例句 POST 消耗脚本响应，能力 GET 不占队列，避免依赖两个 SwiftUI task 的执行顺序。
/// URLProtocol 在后台线程调用处理器，所以通过锁保护可变数组；额外请求直接失败，不能静默循环。
private final class SentenceSheetsHTTP {
    private let lock = NSLock()
    private var responses: [MockHTTPResponse]

    init(_ responses: [MockHTTPResponse]) { self.responses = responses }

    func handle(_ request: URLRequest) throws -> MockHTTPResponse {
        if request.httpMethod == "GET", request.url?.path == "/api/v1/ai/capabilities" {
            return sentenceSheetsJSON(#"{"configured":true,"examplesAvailable":true,"message":"可用"}"#)
        }
        if request.httpMethod == "GET", request.url?.path == "/api/v1/tts/status" {
            return sentenceSheetsJSON(#"{"configured":false}"#)
        }
        lock.lock()
        defer { lock.unlock() }
        guard request.httpMethod == "POST", request.url?.path == "/api/v1/ai/examples", !responses.isEmpty else {
            XCTFail("未预期请求：\(request.httpMethod ?? "") \(request.url?.path ?? "")")
            throw URLError(.badServerResponse)
        }
        return responses.removeFirst()
    }
}

/// 手动控制 SSE 的完成时机；关闭时结束流，避免测试留下仍在等待事件的消费任务。
/// cancel 可从不同线程或多个清理路径进入，锁保护标志，重复结束 continuation 是安全的。
private final class SentenceSheetsStream: @unchecked Sendable {
    private let events: AsyncStream<Result<SSEEvent, APIError>>
    private let continuation: AsyncStream<Result<SSEEvent, APIError>>.Continuation
    private let lock = NSLock()
    private var didCancel = false

    init() {
        var stored: AsyncStream<Result<SSEEvent, APIError>>.Continuation!
        events = AsyncStream { stored = $0 }
        continuation = stored
    }

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didCancel
    }

    var connection: SSEConnection {
        SSEConnection(events: events, cancel: { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            self.didCancel = true
            self.lock.unlock()
            self.continuation.finish()
        })
    }

    func complete() {
        continuation.yield(.success(SSEEvent(event: "result", data: sentenceSheetsExplanationResult)))
        continuation.finish()
    }

    deinit { continuation.finish() }
}

/// 播放时发送真实模型需要的 started 回调，只记录释放，不创建 AVAudioPlayer 或播放声音。
@MainActor
private final class SentenceSheetsPlayback: TTSPlaybackGroup {
    private let started: () -> Void
    private(set) var disposed = false
    init(started: @escaping () -> Void) { self.started = started }
    func play() { started() }
    func dispose() { disposed = true }
}

private func sentenceSheetsJSON(_ text: String) -> MockHTTPResponse {
    MockHTTPResponse(chunks: [Data(text.utf8)])
}

private func sentenceSheetsExamples(cached: Bool) -> MockHTTPResponse {
    sentenceSheetsJSON("""
    {"status":"ready","message":"例句已就绪","cached":\(cached),
    "examples":[{"text":"We learn together.","translation":"我们一起学习。"}]}
    """)
}

private let sentenceSheetsExplanationResult = #"{"status":"ready","message":"已就绪","explanation":{"structure":"主谓结构。","grammarPoints":["注意时态。"],"pitfalls":["不要漏掉主语。"]},"cached":true}"#
private let sentenceSheetsLesson = #"{"id":"10","courseId":"7","title":"课文","version":4,"sentences":[{"text":"First.","translation":"第一句。"},{"text":"Second.","translation":"第二句。"}],"progress":null}"#

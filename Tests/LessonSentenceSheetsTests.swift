import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// S7：挂载生产 modifier，验证系统 sheet 与例句请求之间的真实连接。
/// 网络使用进程内 URLProtocol；不访问真实 AI、账号或扬声器。本文件需要 iOS XCTest 宿主运行。
@MainActor
final class LessonSentenceSheetsTests: XCTestCase {
    func testExamplesSheetAutomaticallyLoadsCachedResultWithOnlyLargeDetent() async throws {
        try await assertAutomaticExamples(cached: true)
    }

    func testExamplesSheetAutomaticallyLoadsFreshResultWithOnlyLargeDetent() async throws {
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
        let (window, controller) = try host(examples, explanation, harness: harness)
        examples.open(target)

        try await waitUntil("自动请求失败后显示错误", in: window) {
            examples.generationError != nil && !examples.isGenerating && self.presentedSheet(controller) != nil
        }
        let presented = try XCTUnwrap(presentedSheet(controller))
        try assertLargeDismissibleSheet(presented)
        XCTAssertEqual(examples.target, target, "失败后必须保留当前句，用户才能原地重试")
        XCTAssertNil(examples.response)
        XCTAssertTrue(examples.canGenerate)
        XCTAssertEqual(examples.generateTitle, "重试获取例句")

        // 明确模拟 SwiftUI 重新执行自动任务。用请求数断言“不循环”，不以等待一段时间没有变化作为证据。
        await examples.generateIfNeeded(for: target)
        await examples.generateIfNeeded(for: target)
        XCTAssertEqual(exampleRequests(harness).count, 1, "已有失败时自动入口不能再次 POST")
        XCTAssertTrue(presentedSheet(controller) === presented, "错误状态更新不应关闭再重开 sheet")

        // 这是重试按钮调用的生产方法；自动任务与用户明确重试必须具有不同的行为。
        await examples.generate()
        XCTAssertNil(examples.generationError)
        XCTAssertEqual(examples.response?.status, "ready")
        XCTAssertEqual(examples.response?.cached, true)
        let requests = exampleRequests(harness)
        XCTAssertEqual(requests.count, 2)
        for request in requests { try assertSentenceSource(request, version: 4, index: 0) }
        examples.close()
        try await waitUntil("失败重试测试的 sheet 已关闭", in: window) {
            controller.presentedViewController == nil
        }
    }

    func testDismissingPendingExamplesCancelsRequestAndReopeningAutomaticallyFetchesAgain() async throws {
        let started = expectation(description: "sheet 自动发起的例句请求已经开始")
        let stopped = expectation(description: "关闭 sheet 后挂起的网络请求被取消")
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
        let (window, controller) = try host(examples, unusedExplanation(), harness: harness)
        examples.open(target)
        // 先等待 UIKit 完成呈现，再等待网络事件；模拟器首次挂载和动画耗时不应算进请求的 3 秒预算。
        // 请求仍必须由生产 sheet 的 task 自动发起，测试不会手动调用 generate 绕过界面接线。
        try await waitUntil("挂起请求对应的例句 sheet 已呈现", in: window) {
            self.presentedSheet(controller) != nil
        }
        await fulfillment(of: [started], timeout: 3)
        XCTAssertTrue(examples.isGenerating)
        await examples.generateIfNeeded(for: target)
        XCTAssertEqual(exampleRequests(harness).count, 1, "正在请求时重复 task 不能创建第二条连接")

        // 不直接调用 model.close：让生产 sheet 的 Binding 收到系统关闭回调，才能检测漏接 close() 的回归。
        try await dismissThroughPresentationDelegate(controller)
        await fulfillment(of: [stopped], timeout: 3)
        try await waitUntil("系统关闭已清空例句目标", in: window) {
            examples.target == nil && controller.presentedViewController == nil
        }
        XCTAssertFalse(examples.isGenerating)
        XCTAssertNil(examples.response)
        XCTAssertNil(examples.generationError, "主动关闭不是请求失败")

        // 再次打开同一句也必须自动请求；上次关闭不能留下阻止新任务的 busy、错误或结果状态。
        examples.open(target)
        try await waitUntil("重新打开后自动取得例句", in: window) {
            examples.response?.status == "ready" && self.presentedSheet(controller) != nil
        }
        XCTAssertEqual(examples.target, target)
        let requests = exampleRequests(harness)
        XCTAssertEqual(requests.count, 2)
        for request in requests { try assertSentenceSource(request, version: 4, index: 0) }
        examples.close()
        try await waitUntil("重新打开的 sheet 已关闭", in: window) {
            controller.presentedViewController == nil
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
        let (window, controller) = try host(examples, unusedExplanation(), harness: harness)
        examples.open(oldTarget)
        // 把“视图已经呈现”和“自动请求已经开始”分成两个可观察条件，避免冷启动挤占网络等待时间。
        // 仍检查原请求开始、被取消和新句请求的完整链路，不跳过任何请求生命周期断言。
        try await waitUntil("切句前 sheet 已呈现", in: window) {
            self.presentedSheet(controller) != nil
        }
        await fulfillment(of: [started], timeout: 3)

        // 不先关闭 UIKit sheet，直接改变生产模型目标，覆盖 .task(id: target) 的重新执行。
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
        try await waitUntil("切句测试的 sheet 已关闭", in: window) {
            controller.presentedViewController == nil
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

    func testExplanationUsesLargeDismissibleSheetAndSystemCloseCancelsPendingStream() async throws {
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
        let (window, controller) = try host(examples, explanation, harness: harness)
        explanation.open(target)
        try await waitUntil("详解 sheet 已呈现", in: window) {
            self.presentedSheet(controller) != nil
        }
        try assertLargeDismissibleSheet(try XCTUnwrap(presentedSheet(controller)))
        XCTAssertTrue(explanation.isGenerating)
        XCTAssertEqual(targets, [target], "结果视图出现时不能重复启动 open 已发起的 SSE")

        try await dismissThroughPresentationDelegate(controller)
        try await waitUntil("系统关闭已取消详解流", in: window) {
            explanation.target == nil && first.cancelled && controller.presentedViewController == nil
        }
        XCTAssertFalse(explanation.isGenerating)
        XCTAssertNil(explanation.content)
        XCTAssertNil(explanation.errorMessage)
        XCTAssertTrue(explanation.preview.isEmpty)

        explanation.open(target)
        second.complete()
        try await waitUntil("重开详解后结果可见", in: window) {
            explanation.content?.status == "ready" && self.presentedSheet(controller) != nil
        }
        XCTAssertEqual(targets, [target, target])
        XCTAssertEqual(explanation.content?.explanation?.structure, "主谓结构。")
        XCTAssertEqual(explanation.content?.cached, true)
        explanation.close()
        try await waitUntil("详解结果关闭后系统 sheet 消失", in: window) {
            controller.presentedViewController == nil
        }
    }

    func testOpeningAndClosingBothSheetsPreservesLessonTTSAndReaderPosition() async throws {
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
        let highlight = lessonModel.highlightedSentenceIndex
        let position = lessonModel.positionMs
        let group = try XCTUnwrap(groups.first)
        let (window, controller) = try host(
            lessonModel.examples, lessonModel.explanation, harness: harness,
            onWillRead: { reading.stop() }
        )

        // 正文朗读第一句时查看第二句，开关结果 sheet 不应被当成“朗读例句”的音频切换操作。
        lessonModel.examples.open(sentenceTarget(index: 1))
        try await waitUntil("例句结果已经自动加载", in: window) {
            lessonModel.examples.response != nil && self.presentedSheet(controller) != nil
        }
        assertReaderUnchanged()
        lessonModel.examples.close()
        try await waitUntil("例句 sheet 已关闭", in: window) { controller.presentedViewController == nil }
        assertReaderUnchanged()
        lessonModel.explanation.open(LessonExplanationTarget(lesson: lesson, index: 1))
        try await waitUntil("详解结果已经自动加载", in: window) {
            lessonModel.explanation.content != nil && self.presentedSheet(controller) != nil
        }
        assertReaderUnchanged()
        lessonModel.explanation.close()
        try await waitUntil("详解 sheet 已关闭", in: window) { controller.presentedViewController == nil }
        assertReaderUnchanged()

        // 集中核对同一组可观察状态，避免只验证索引，却漏掉朗读被意外停止或播放器被释放。
        func assertReaderUnchanged(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(reading.isReading, file: file, line: line)
            XCTAssertFalse(group.disposed, file: file, line: line)
            XCTAssertEqual(groups.count, 1, file: file, line: line)
            XCTAssertEqual(reading.currentSentenceIndex, 0, file: file, line: line)
            XCTAssertEqual(lessonModel.currentSentenceIndex, index, file: file, line: line)
            XCTAssertEqual(lessonModel.highlightedSentenceIndex, highlight, file: file, line: line)
            XCTAssertEqual(lessonModel.positionMs, position, file: file, line: line)
        }
    }

    private func assertAutomaticExamples(cached: Bool) async throws {
        let script = SentenceSheetsHTTP([sentenceSheetsExamples(cached: cached)])
        let harness = try NetworkTestHarness(handler: script.handle)
        let examples = makeExamples(harness)
        await examples.refreshCapability()
        let target = sentenceTarget()
        examples.open(target)
        XCTAssertTrue(exampleRequests(harness).isEmpty, "尚未挂载 sheet 时 open 不得自行请求")
        var readCallbacks = 0
        let (window, controller) = try host(examples, unusedExplanation(), harness: harness,
                                            onWillRead: { readCallbacks += 1 })
        // 只打开目标，没有调用 generate；结果只能来自生产 modifier 中的自动任务。
        try await waitUntil("例句 sheet 自动请求完成", in: window) {
            examples.response != nil && !examples.isGenerating && self.presentedSheet(controller) != nil
        }
        try assertLargeDismissibleSheet(try XCTUnwrap(presentedSheet(controller)))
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
        try await waitUntil("模型关闭后例句 sheet 消失", in: window) {
            controller.presentedViewController == nil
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
        -> (UIWindow, UIHostingController<AnyView>) {
        // 唯一的 sheet 实现来自生产 modifier；测试不复制 .sheet、Binding 或自动 task。
        let content = Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(LessonSentenceSheets(examples: examples, explanation: explanation, onWillRead: onWillRead))
        let controller = UIHostingController(rootView: AnyView(content))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        // 即使断言抛错也要拆除窗口、取消任务，并保证取消发生时网络夹具仍然存活。
        addTeardownBlock { @MainActor in
            controller.dismiss(animated: false)
            examples.close()
            explanation.close()
            window.isHidden = true
            window.rootViewController = nil
            withExtendedLifetime(harness) {}
        }
        return (window, controller)
    }

    private func presentedSheet(_ controller: UIViewController) -> UIViewController? {
        // 此辅助方法只判断“呈现完成，可以读取配置”。判断关闭完成时要直接检查
        // controller.presentedViewController == nil，不能把仍在关闭动画中的弹层误当成已经移除。
        guard let presented = controller.presentedViewController,
              !presented.isBeingPresented, !presented.isBeingDismissed,
              presented.viewIfLoaded?.window != nil else { return nil }
        return presented
    }

    private func assertLargeDismissibleSheet(_ presented: UIViewController,
                                            file: StaticString = #filePath, line: UInt = #line) throws {
        // 检查 UIKit 实际拿到的配置，避免只确认 SwiftUI 源码里“写了 large”却没有作用到外层 sheet。
        let presentation = try XCTUnwrap(presented.presentationController as? UISheetPresentationController,
                                        "必须由系统 sheet 呈现", file: file, line: line)
        XCTAssertEqual(presentation.detents.map(\.identifier), [.large], file: file, line: line)
        XCTAssertTrue(presentation.prefersGrabberVisible, file: file, line: line)
        XCTAssertFalse(presented.isModalInPresentation, "不能禁用下滑关闭", file: file, line: line)
        XCTAssertNotEqual(presentation.delegate?.presentationControllerShouldDismiss?(presentation), false,
                          "呈现代理不能拒绝交互式关闭", file: file, line: line)
    }

    private func dismissThroughPresentationDelegate(_ controller: UIViewController) async throws {
        let presented = try XCTUnwrap(presentedSheet(controller))
        try assertLargeDismissibleSheet(presented)
        let presentation = try XCTUnwrap(presented.presentationController)
        let delegate = try XCTUnwrap(presentation.delegate, "SwiftUI 必须接收系统关闭并更新 Binding")
        // UIKit 的程序化 dismiss 不保证发送交互式关闭回调，因此显式调用系统公开代理协议。
        // 这覆盖下滑关闭的 Binding/清理路径，不冒充 XCUITest 中真实手指的拖动手势。
        delegate.presentationControllerWillDismiss?(presentation)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            presented.dismiss(animated: false) { continuation.resume() }
        }
        delegate.presentationControllerDidDismiss?(presentation)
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

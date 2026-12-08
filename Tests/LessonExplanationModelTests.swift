import Combine
import Foundation
import XCTest
@testable import EnglishLearning

/// 使用手动驱动的 SSE 流验证展开状态和取消；不依赖真实 AI 或固定 sleep。
@MainActor
final class LessonExplanationModelTests: XCTestCase {
    func testOpenImmediatelyShowsWaitingStateAndDeduplicatesSameTarget() {
        let stream = ExplanationControlledStream()
        var calls = 0
        let model = LessonExplanationModel { _ in calls += 1; return stream.connection }
        XCTAssertNil(model.target)
        model.open(target())
        XCTAssertEqual(model.target, target())
        XCTAssertTrue(model.isGenerating, "首段未返回时也必须立即显示等待提示")
        XCTAssertNil(model.content)
        model.open(target())
        XCTAssertEqual(calls, 1)
        model.close()
        XCTAssertTrue(stream.cancelled)
        XCTAssertNil(model.target)
        XCTAssertFalse(model.isGenerating)
    }

    func testLeavingExplanationTabCancelsStreamWithoutStartingAnotherRequest() {
        let stream = ExplanationControlledStream()
        var calls = 0
        let model = LessonExplanationModel { _ in calls += 1; return stream.connection }
        var actions = LessonSentenceActionState()
        actions.toggleSentence(0, closeContent: { model.close() })
        actions.select(.explanation, closeContent: { model.close() })
        XCTAssertEqual(calls, 0, "选择 Tab 只切换内容，不能自动请求 AI")
        model.open(target())
        XCTAssertTrue(model.isGenerating)

        // 内容移出视图树前必须取消 SSE，防止不可见的旧生成继续更新页面。
        actions.select(.examples, closeContent: { model.close() })
        XCTAssertTrue(stream.cancelled)
        XCTAssertFalse(model.isGenerating)
        XCTAssertNil(model.target)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(actions.selectedTab, .examples)
    }

    func testCloseAndSwitchDiscardLateEvents() async {
        let first = ExplanationControlledStream()
        let second = ExplanationControlledStream()
        var calls = 0
        let model = LessonExplanationModel { _ in
            calls += 1
            return calls == 1 ? first.connection : second.connection
        }
        model.open(target())
        model.open(target(index: 1))
        XCTAssertTrue(first.cancelled)
        first.send("delta", #"{"text":"{\"structure\":\"旧内容"}"#)
        let arrived = expectation(description: "新流预览可见")
        let observation = model.$preview.sink { if $0 == "新内容" { arrived.fulfill() } }
        second.send("delta", #"{"text":"{\"structure\":\"新内容"}"#)
        await fulfillment(of: [arrived], timeout: 2)
        withExtendedLifetime(observation) {}
        XCTAssertEqual(model.target?.sentenceIndex, 1)
        XCTAssertEqual(model.preview, "新内容")
        model.close()
        second.send("delta", #"{"text":"收起后迟到"}"#)
        XCTAssertNil(model.target)
        XCTAssertTrue(model.preview.isEmpty)
        XCTAssertTrue(second.cancelled)
    }

    func testEOFOffersRetryAndRetryClearsOldPartialContent() async {
        let first = ExplanationControlledStream()
        let second = ExplanationControlledStream()
        var calls = 0
        let model = LessonExplanationModel { _ in
            calls += 1
            return calls == 1 ? first.connection : second.connection
        }
        model.open(target())
        let failed = expectation(description: "EOF 显示失败")
        let observation = model.$errorMessage.sink { if $0 != nil { failed.fulfill() } }
        first.send("delta", #"{"text":"{\"structure\":\"不完整"}"#)
        first.finish()
        await fulfillment(of: [failed], timeout: 2)
        withExtendedLifetime(observation) {}
        XCTAssertFalse(model.isGenerating)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertEqual(model.preview, "不完整")
        XCTAssertEqual(model.target, target(), "失败后讲解区应保持展开，才能提供重试")
        model.retry()
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(model.isGenerating)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.preview.isEmpty)
        model.close()
    }

    func testResetClearsPreviewAndCachedResultCompletesExpandedSection() async {
        let stream = ExplanationControlledStream()
        let model = LessonExplanationModel { _ in stream.connection }
        model.open(target())
        let completed = expectation(description: "result 正式完成")
        let observation = model.$isGenerating.sink { if !$0 { completed.fulfill() } }
        stream.send("delta", #"{"text":"{\"structure\":\"旧的未完成讲解"}"#)
        stream.send("reset", "{}")
        stream.send("result", #"{"status":"ready","message":"已就绪","explanation":{"structure":"主谓结构。","grammarPoints":["注意时态。"],"pitfalls":["不要漏掉主语。"]},"cached":true}"#)
        await fulfillment(of: [completed], timeout: 2)
        // 已经观察到本次生成完成，立即取消订阅；后面的 close() 也会发布 false，
        // 若仍监听就会重复 fulfill 同一个 expectation，导致 XCTest 断言失败甚至崩溃。
        observation.cancel()
        XCTAssertEqual(model.content?.explanation?.structure, "主谓结构。")
        XCTAssertEqual(model.content?.cached, true)
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.preview.isEmpty)
        XCTAssertEqual(model.target, target(), "生成完成后保持本句讲解展开")
        model.close()
        XCTAssertNil(model.content)
    }

    func testBusinessErrorRemainsExpandedAndCanRetry() async {
        let stream = ExplanationControlledStream()
        let model = LessonExplanationModel { _ in stream.connection }
        model.open(target())
        let failed = expectation(description: "业务错误可见")
        let observation = model.$errorMessage.sink { if $0 != nil { failed.fulfill() } }
        stream.send("error", #"{"code":"AI_NOT_CONFIGURED","message":"请配置 AI 服务"}"#)
        await fulfillment(of: [failed], timeout: 2)
        withExtendedLifetime(observation) {}
        XCTAssertTrue(model.errorMessage?.contains("请配置 AI 服务") == true)
        XCTAssertEqual(model.target, target())
        XCTAssertFalse(model.isGenerating)
        model.close()
    }

    func testNewVersionDoesNotReuseSameSentenceState() {
        let stream = ExplanationControlledStream()
        var targets: [LessonExplanationTarget] = []
        let model = LessonExplanationModel { target in targets.append(target); return stream.connection }
        model.open(target(version: 1))
        model.open(target(version: 2))
        XCTAssertEqual(targets.map(\.contentVersion), [1, 2])
        XCTAssertEqual(model.target?.contentVersion, 2)
        model.close()
    }

    private func target(index: Int = 0, version: Int = 1) -> LessonExplanationTarget {
        let sentence = LessonSentence(text: "Hello.", translation: "你好。", startMs: nil, endMs: nil)
        let lesson = LessonDetail(id: "7", courseId: "1", title: "课文", version: version,
                                  sentences: [sentence, sentence], progress: nil)
        return LessonExplanationTarget(lesson: lesson, index: index)
    }
}

/// cancel 故意不结束 continuation，以模拟已经排队、来不及撤回的旧事件。
/// 生产 SSEConnection 会真正取消 URLSession；本夹具用于额外验证模型代次隔离。
private final class ExplanationControlledStream: @unchecked Sendable {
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
        })
    }

    func send(_ event: String, _ data: String) { continuation.yield(.success(SSEEvent(event: event, data: data))) }
    func finish() { continuation.finish() }
    deinit { continuation.finish() }
}

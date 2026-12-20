import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 验证 P7 口语任务页的卡片展示纯逻辑、列表页「参考回答」朗读协调器，以及进页最小网络请求边界。
@MainActor
final class SpeakingTasksPresentationTests: XCTestCase {
    // MARK: - 卡片展示纯逻辑测试

    func testCardPresentationExtractsFirstNonEmptyTrimmedPatternAndFormatsStatus() throws {
        let task = try makeTask(patterns: ["   ", "\n\t", "  I'd like a latte, please.  ", "Second line"])
        let completion = try makeCompletion(taskId: task.id, rating: 4)
        let row = SpeakingTaskRow(
            task: task,
            completionCount: 2,
            latestCompletion: completion,
            historyLoaded: true
        )

        let presentation = SpeakingTaskCardPresentation(row: row)
        XCTAssertEqual(presentation.primaryPattern, "I'd like a latte, please.")
        XCTAssertTrue(presentation.canReadPattern)
        XCTAssertEqual(presentation.statusSummary, "已完成 2 次 · 最近自评：4/5")
    }

    func testCardPresentationFallsBackToNilWhenPatternsEmptyOrBlank() throws {
        let emptyTask = try makeTask(patterns: [])
        let emptyRow = SpeakingTaskRow(
            task: emptyTask,
            completionCount: 0,
            latestCompletion: nil,
            historyLoaded: false
        )
        let emptyPresentation = SpeakingTaskCardPresentation(row: emptyRow)
        XCTAssertNil(emptyPresentation.primaryPattern)
        XCTAssertFalse(emptyPresentation.canReadPattern)
        XCTAssertEqual(emptyPresentation.statusSummary, "完成次数待加载 · 最近自评待加载")

        let blankTask = try makeTask(patterns: ["", "   \n  "])
        let blankRow = SpeakingTaskRow(
            task: blankTask,
            completionCount: 0,
            latestCompletion: nil,
            historyLoaded: true
        )
        let blankPresentation = SpeakingTaskCardPresentation(row: blankRow)
        XCTAssertNil(blankPresentation.primaryPattern)
        XCTAssertFalse(blankPresentation.canReadPattern)
        XCTAssertEqual(blankPresentation.statusSummary, "已完成 0 次 · 尚未自评")
    }

    // MARK: - 列表页参考回答朗读协调器测试

    func testCoordinatorLazyChecksCapabilityPlaysTogglesSwitchesAndStopsOnExit() async throws {
        let fake = FakeSpeakingReadingFactory()
        let coordinator = SpeakingTaskAudioCoordinator(reading: fake.makeModel())

        // 构造协调器时绝不主动发能力探测请求。
        XCTAssertEqual(fake.statusCallCount, 0)
        XCTAssertNil(coordinator.activeTaskID)

        // 空句型或纯空白点击：不触发能力检查，也不创建播放组。
        await coordinator.toggleAndWait(taskID: "empty-task", pattern: "   \n ")
        XCTAssertEqual(fake.statusCallCount, 0)
        XCTAssertTrue(fake.groups.isEmpty)
        XCTAssertNil(coordinator.activeTaskID)

        // 首次点击有效任务：懒触发一次能力查询并播报首条句型。
        await coordinator.toggleAndWait(taskID: "cafe", pattern: "I'd like a coffee, please.")
        XCTAssertEqual(fake.statusCallCount, 1)
        XCTAssertEqual(coordinator.activeTaskID, "cafe")
        XCTAssertTrue(coordinator.isActive(taskID: "cafe"))
        XCTAssertEqual(fake.groups.map(\.text), ["I'd like a coffee, please."])
        XCTAssertEqual(fake.groups.first?.playCount, 1)

        // 再次点击同一任务：立即停止并释放当前播放组。
        await coordinator.toggleAndWait(taskID: "cafe", pattern: "I'd like a coffee, please.")
        XCTAssertNil(coordinator.activeTaskID)
        XCTAssertFalse(coordinator.isActive(taskID: "cafe"))
        XCTAssertEqual(fake.groups.first?.disposed, true)

        // 点击新任务：复用已检查的能力（不再重复请求 status），先停后播新句型。
        await coordinator.toggleAndWait(taskID: "hotel", pattern: "I have a reservation.")
        XCTAssertEqual(fake.statusCallCount, 1)
        XCTAssertEqual(coordinator.activeTaskID, "hotel")
        XCTAssertTrue(coordinator.isActive(taskID: "hotel"))
        XCTAssertEqual(fake.groups.count, 2)
        XCTAssertEqual(fake.groups.last?.text, "I have a reservation.")

        // 直接切换到第三个任务：自动释放前一个播放组并播放第三个任务。
        await coordinator.toggleAndWait(taskID: "airport", pattern: "Where is boarding gate 5?")
        XCTAssertEqual(fake.statusCallCount, 1)
        XCTAssertEqual(fake.groups[1].disposed, true)
        XCTAssertEqual(coordinator.activeTaskID, "airport")
        XCTAssertTrue(coordinator.isActive(taskID: "airport"))
        XCTAssertEqual(fake.groups.last?.text, "Where is boarding gate 5?")

        // 音频自然播放结束：自动复位激活态。
        let thirdGroup = try XCTUnwrap(fake.groups.last)
        thirdGroup.started()
        thirdGroup.done()
        XCTAssertNil(coordinator.activeTaskID)
        XCTAssertFalse(coordinator.isActive(taskID: "airport"))

        // 再次播放并在离页时调用 stop()：应立即停止播放，但保留能力以便返回页面后继续朗读。
        await coordinator.toggleAndWait(taskID: "cafe", pattern: "Can I get a receipt?")
        XCTAssertTrue(coordinator.isActive(taskID: "cafe"))
        coordinator.stop()
        XCTAssertNil(coordinator.activeTaskID)
        XCTAssertEqual(fake.groups.last?.disposed, true)

        await coordinator.toggleAndWait(taskID: "cafe", pattern: "Can I get a receipt?")
        XCTAssertTrue(coordinator.isActive(taskID: "cafe"))
        XCTAssertEqual(fake.statusCallCount, 1)
        coordinator.stop()
    }

    // MARK: - 进页最小网络请求回归测试

    func testMountingSpeakingTasksViewOnlyFetchesTasksAndCompletionsWithoutChatOrTTSRequests() async throws {
        let harness = try NetworkTestHarness { request in
            switch request.url?.path {
            case "/api/v1/speaking-tasks":
                return try speakingTasksJSON([speakingTaskJSON()])
            case "/api/v1/me/speaking-task-completions":
                return try speakingTasksJSON([speakingCompletionJSON()])
            default:
                XCTFail("挂载 SpeakingTasksView 时出现未预期请求：\(request.url?.path ?? "")")
                return MockHTTPResponse(statusCode: 404)
            }
        }

        let controller = UIHostingController(
            rootView: NavigationStack {
                SpeakingTasksView(service: speakingTasksTestService(harness))
            }
        )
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

        for _ in 0..<150 {
            window.layoutIfNeeded()
            let paths = Set(harness.requests.compactMap { $0.url?.path })
            if paths.contains("/api/v1/speaking-tasks") &&
                paths.contains("/api/v1/me/speaking-task-completions") {
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        let requestedPaths = Set(harness.requests.compactMap { $0.url?.path })
        XCTAssertEqual(
            requestedPaths,
            Set(["/api/v1/speaking-tasks", "/api/v1/me/speaking-task-completions"]),
            "进入口语任务页只应加载任务目录与完成历史，不得预发 TTS 或聊天请求"
        )
    }

    // MARK: - 辅助夹具构造

    private func makeTask(patterns: [String]) throws -> SpeakingTask {
        var json = speakingTaskJSON()
        json["patterns"] = patterns
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(SpeakingTask.self, from: data)
    }

    private func makeCompletion(taskId: String, rating: Int) throws -> SpeakingTaskCompletion {
        let data = try JSONSerialization.data(withJSONObject: speakingCompletionJSON(taskId: taskId, rating: rating))
        return try JSONDecoder().decode(SpeakingTaskCompletion.self, from: data)
    }
}

/// 轻量假 TTS 工厂，用于在不访问扬声器和真实网络的情况下测试协调器行为。
@MainActor
private final class FakeSpeakingReadingFactory {
    var statusCallCount = 0
    var statusResult = true
    var groups: [FakeSpeakingPlaybackGroup] = []

    func makeModel() -> TTSReadingModel {
        TTSReadingModel(
            status: { [weak self] in
                guard let self = self else { return false }
                self.statusCallCount += 1
                return self.statusResult
            },
            prepare: { [weak self] text, started, done, failed in
                let group = FakeSpeakingPlaybackGroup(
                    text: text,
                    started: started,
                    done: done,
                    failed: failed
                )
                self?.groups.append(group)
                return group
            }
        )
    }
}

/// 假播放组句柄：记录 play / dispose 调用并允许测试手动触发 started / done / failed。
@MainActor
private final class FakeSpeakingPlaybackGroup: TTSPlaybackGroup {
    let text: String
    let started: () -> Void
    let done: () -> Void
    let failed: () -> Void
    private(set) var playCount = 0
    private(set) var disposed = false

    init(text: String, started: @escaping () -> Void, done: @escaping () -> Void, failed: @escaping () -> Void) {
        self.text = text
        self.started = started
        self.done = done
        self.failed = failed
    }

    func play() {
        playCount += 1
    }

    func dispose() {
        disposed = true
    }
}

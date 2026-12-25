import Foundation
import XCTest
@testable import EnglishLearning

/// `AppHaptics` 11 级触觉反馈体系确定性单元测试：
/// 通过注入 `MockHapticFeedbackProvider`、手动时钟与手动延迟释放调度器，
/// 无需真机 Taptic Engine、零 `sleep` 精确验证全部 11 级映射、预热配对、50ms 边沿节流与 1.0s 延迟释放。
@MainActor
final class AppHapticsTests: XCTestCase {
    private enum RecordedEvent: Equatable {
        case prepareSelection
        case prepareImpact(AppHapticImpactStyle)
        case prepareNotification
        case selection
        case impact(AppHapticImpactStyle, CGFloat)
        case notification(AppHapticNotificationType)
        case recycleGenerators
    }

    @MainActor
    private final class MockHapticFeedbackProvider: HapticFeedbackProviding {
        var events: [RecordedEvent] = []

        func prepareSelection() { events.append(.prepareSelection) }
        func prepareImpact(_ style: AppHapticImpactStyle) { events.append(.prepareImpact(style)) }
        func prepareNotification() { events.append(.prepareNotification) }
        func triggerSelection() { events.append(.selection) }
        func triggerImpact(_ style: AppHapticImpactStyle, intensity: CGFloat) {
            events.append(.impact(style, intensity))
        }
        func triggerNotification(_ type: AppHapticNotificationType) {
            events.append(.notification(type))
        }
        func scheduleRecycleGenerators() { events.append(.recycleGenerators) }
    }

    func testAllElevenHapticLevelsMapToExactUIKitStylesAndIntensities() {
        let provider = MockHapticFeedbackProvider()
        var currentTime: TimeInterval = 10.0
        let engine = AppHapticsEngine(
            provider: provider,
            now: { currentTime },
            throttleInterval: 0.05,
            releaseDelay: 1.0,
            delayScheduler: { _, _ in }
        )

        let cases: [(AppHapticKind, RecordedEvent)] = [
            (.tap, .selection),
            (.veryLight, .impact(.light, 0.3)),
            (.click05, .impact(.light, 0.3)),
            (.click06, .impact(.light, 0.4)),
            (.light, .impact(.light, 1.0)),
            (.soft, .impact(.soft, 1.0)),
            (.medium, .impact(.medium, 1.0)),
            (.rigid(intensity: 0.8), .impact(.rigid, 0.8)),
            (.heavy, .impact(.heavy, 1.0)),
            (.success, .notification(.success)),
            (.warning, .notification(.warning)),
            (.error, .notification(.error)),
        ]

        for (kind, expected) in cases {
            currentTime += 1.0
            let emitted = engine.trigger(kind)
            XCTAssertTrue(emitted, "每级触觉在超出节流窗后都应成功触发：\(kind)")
            XCTAssertEqual(provider.events.last, expected)
        }
        XCTAssertEqual(AppHapticKind.click05, .veryLight)
    }

    func testPrepareCallsForwardBeforeTrigger() {
        let provider = MockHapticFeedbackProvider()
        let engine = AppHapticsEngine(
            provider: provider,
            now: { 1.0 },
            delayScheduler: { _, _ in }
        )

        engine.prepareTap()
        engine.prepareImpact(.medium)
        engine.prepareNotification()
        engine.trigger(.medium)

        XCTAssertEqual(provider.events, [
            .prepareSelection,
            .prepareImpact(.medium),
            .prepareNotification,
            .impact(.medium, 1.0),
        ])
    }

    func testFiftyMillisecondThrottleSuppressesRapidSameKindButAllowsDistinctKinds() {
        let provider = MockHapticFeedbackProvider()
        var currentTime: TimeInterval = 100.0
        let engine = AppHapticsEngine(
            provider: provider,
            now: { currentTime },
            throttleInterval: 0.05,
            delayScheduler: { _, _ in }
        )

        // 首次触发成功
        XCTAssertTrue(engine.trigger(.tap))
        // 20ms 后同类事件被节流
        currentTime += 0.02
        XCTAssertFalse(engine.trigger(.tap))
        // 同一时刻不同语义级别不被节流（如左滑进入取消区立刻从 tap 切到 rigid）
        XCTAssertTrue(engine.trigger(.rigid(intensity: 0.8)))
        // 再过 31ms（距首次 tap 已 51ms > 50ms），同类事件恢复允许触发
        currentTime += 0.031
        XCTAssertTrue(engine.trigger(.tap))

        XCTAssertEqual(provider.events, [
            .selection,
            .impact(.rigid, 0.8),
            .selection,
        ])
    }

    func testDelayedReleaseWaitsOneSecondAndCoalescesConsecutiveTriggers() {
        let provider = MockHapticFeedbackProvider()
        var currentTime: TimeInterval = 0.0
        var scheduled: [(delay: TimeInterval, work: @MainActor () -> Void)] = []
        let engine = AppHapticsEngine(
            provider: provider,
            now: { currentTime },
            throttleInterval: 0.05,
            releaseDelay: 1.0,
            delayScheduler: { delay, work in
                scheduled.append((delay: delay, work: work))
            }
        )

        // 连续两次触发（间隔 0.2s），每次都按 1.0s 安排延迟回收
        engine.trigger(.light)
        currentTime += 0.2
        engine.trigger(.medium)

        XCTAssertEqual(scheduled.count, 2)
        XCTAssertEqual(scheduled[0].delay, 1.0, accuracy: 0.0001)
        XCTAssertEqual(scheduled[1].delay, 1.0, accuracy: 0.0001)

        // 先执行第一次过期的回收闭包：由于被第二次触发推迟了代次，绝不能提前回收
        scheduled[0].work()
        XCTAssertFalse(provider.events.contains(.recycleGenerators))

        // 再执行最后一次静止 1.0s 后的回收闭包：此时正式回收生成器
        scheduled[1].work()
        XCTAssertEqual(provider.events.filter { $0 == .recycleGenerators }.count, 1)
    }

    func testNonFiniteRigidIntensitySafelyFallsBackToOne() {
        let provider = MockHapticFeedbackProvider()
        let engine = AppHapticsEngine(provider: provider, now: { 1.0 }, delayScheduler: { _, _ in })

        engine.trigger(.rigid(intensity: .nan))
        XCTAssertEqual(provider.events.last, .impact(.rigid, 1.0))
    }
}

import XCTest
@testable import EnglishLearning

/// 直接验证 Web 的边界值和动作优先级，测试不需要真实触摸或麦克风。
final class ChatRecordingGestureTests: XCTestCase {
    func testIdleAndDuplicateReleaseCannotProduceSend() {
        var gesture = ChatRecordingGesture()
        XCTAssertEqual(gesture.state, .idle)
        gesture.move(x: 0, y: -100, width: 200)
        XCTAssertEqual(gesture.state, .idle)
        XCTAssertNil(gesture.finish(durationMs: 2_000))
        gesture.begin()
        XCTAssertEqual(gesture.state, .pressing)
        XCTAssertEqual(gesture.finish(durationMs: 1_000), .send)
        XCTAssertEqual(gesture.state, .send)
        XCTAssertNil(gesture.finish(durationMs: 1_000))
        gesture.reset()
        XCTAssertEqual(gesture.state, .idle)
    }

    func testExactTopAndHorizontalBoundariesAndSlideBack() {
        var gesture = ChatRecordingGesture()
        gesture.begin()
        for (x, y, expected) in [
            (0.0, -39.99, ChatRecordingGesture.State.pressing),
            (79.99, -40.0, .cancelZone),
            (80.0, -40.0, .pressing),
            (120.0, -40.0, .pressing),
            (120.01, -40.0, .transcribeZone),
            (300.0, -200.0, .transcribeZone),
            (-20.0, -200.0, .cancelZone),
            (10.0, 0.0, .pressing)
        ] {
            gesture.move(x: x, y: y, width: 200)
            XCTAssertEqual(gesture.state, expected, "位置 \(x), \(y)")
        }
        XCTAssertEqual(gesture.finish(durationMs: 2_000), .send)
    }

    func testEveryZoneShortRecordingAndTimeoutPriority() {
        for (x, action) in [(0.0, ChatRecordingGesture.Action.discard), (100.0, .send), (200.0, .transcribe)] {
            for duration in [0, 999, 1_000, 119_999, 120_000] {
                var gesture = ChatRecordingGesture()
                gesture.begin()
                gesture.move(x: x, y: -40, width: 200)
                let expected: ChatRecordingGesture.Action = duration < 1_000 ? .discard : (duration >= 120_000 ? .send : action)
                XCTAssertEqual(gesture.finish(durationMs: duration), expected)
                XCTAssertFalse(gesture.isHolding)
                XCTAssertNil(gesture.finish(durationMs: duration))
            }
            var gesture = ChatRecordingGesture()
            gesture.begin()
            gesture.move(x: x, y: -100, width: 200)
            XCTAssertEqual(gesture.finish(durationMs: 1_001, timedOut: true), .send)
        }
    }

    func testInvalidCoordinatesDoNotChangeZoneAndResetCancels() {
        var gesture = ChatRecordingGesture()
        gesture.begin()
        gesture.move(x: 0, y: -100, width: 200)
        for (x, y, width) in [(Double.nan, -100.0, 200.0), (200, .infinity, 200), (200, -100, 0)] {
            gesture.move(x: x, y: y, width: width)
            XCTAssertEqual(gesture.state, .cancelZone)
        }
        gesture.reset()
        XCTAssertNil(gesture.finish(durationMs: 2_000))
        gesture.begin()
        XCTAssertEqual(gesture.state, .pressing)
    }

    func testHorizontalSwipeCancelProgressRetreatAndAutoCancelLimit() {
        var gesture = ChatRecordingGesture()
        gesture.begin()

        // 12pt 死区内进度恒为 0
        gesture.move(dx: -10, dy: 0, allowsLock: true)
        XCTAssertEqual(gesture.state, .pressing)
        XCTAssertEqual(gesture.cancelProgress, 0, accuracy: 0.001)

        // 左滑至中段（-48pt，即扣除 12pt 后占 72pt 轨长的一半）
        gesture.move(dx: -48, dy: 0, allowsLock: true)
        XCTAssertEqual(gesture.state, .pressing)
        XCTAssertEqual(gesture.cancelProgress, 0.5, accuracy: 0.001)
        XCTAssertFalse(gesture.didTriggerAutoCancel)

        // 左滑达到取消阈值（-84pt）进入 cancelZone
        gesture.move(dx: -84, dy: 0, allowsLock: true)
        XCTAssertEqual(gesture.state, .cancelZone)
        XCTAssertEqual(gesture.cancelProgress, 1.0, accuracy: 0.001)
        XCTAssertFalse(gesture.didTriggerAutoCancel)

        // 退回阈值内自然回到 pressing
        gesture.move(dx: -30, dy: 0, allowsLock: true)
        XCTAssertEqual(gesture.state, .pressing)
        XCTAssertLessThan(gesture.cancelProgress, 1.0)

        // 左滑达到极限（-120pt）立即标记自动取消
        gesture.move(dx: -120, dy: 0, allowsLock: true)
        XCTAssertEqual(gesture.state, .cancelZone)
        XCTAssertTrue(gesture.didTriggerAutoCancel)
    }

    func testVerticalSwipeLockIsOneWayBlockedDuringPermissionAndGuardsMinimumDuration() {
        var gesture = ChatRecordingGesture()
        gesture.begin()

        // 权限等待阶段（allowsLock == false）即使上滑超过 -68pt 也绝不能提前锁定
        gesture.move(dx: 0, dy: -80, allowsLock: false)
        XCTAssertEqual(gesture.state, .pressing)
        XCTAssertFalse(gesture.isLocked)
        XCTAssertEqual(gesture.lockProgress, 1.0, accuracy: 0.001)

        // 正式开录后（allowsLock == true）垂直上滑达 -68pt 且水平偏移 <= 48pt 即落锁
        gesture.move(dx: 20, dy: -68, allowsLock: true)
        XCTAssertEqual(gesture.state, .locked)
        XCTAssertTrue(gesture.isLocked)
        XCTAssertFalse(gesture.isHolding)
        XCTAssertTrue(gesture.isActive)

        // 单向锁定：后续任意移动与普通松手都不能退出或结束录音
        gesture.move(dx: -150, dy: 0, allowsLock: true)
        XCTAssertEqual(gesture.state, .locked)
        XCTAssertNil(gesture.releaseHoldIfNeeded(durationMs: 3_000))
        XCTAssertEqual(gesture.state, .locked)

        // 锁定态点击「停止并发送」但不足 1 秒：严守最短时长防线判 discard
        XCTAssertEqual(gesture.finishLocked(action: .send, durationMs: 999), .discard)
        XCTAssertEqual(gesture.state, .idle)

        // 再次上滑锁定并满 1 秒以上显式转文字 / 发送 / 120s 超时
        gesture.begin()
        gesture.move(dx: 0, dy: -70, allowsLock: true)
        XCTAssertEqual(gesture.finishLocked(action: .transcribe, durationMs: 1_500), .transcribe)
        XCTAssertEqual(gesture.state, .idle)

        gesture.begin()
        gesture.move(dx: 0, dy: -70, allowsLock: true)
        XCTAssertEqual(gesture.finish(durationMs: 120_000, timedOut: true), .send)
        XCTAssertEqual(gesture.state, .send)
    }
}

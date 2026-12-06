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
}

import XCTest
@testable import EnglishLearning

final class LessonLoopModeTests: XCTestCase {
    func testModesCycleInOrderAndExposeDistinctIconsAndLabels() {
        // 连续转两轮，确保最后一个模式能稳定回到不循环，且不是只验证第一轮。
        var mode = LessonLoopMode.off
        for expected in [LessonLoopMode.sentence, .lesson, .off, .sentence, .lesson, .off] {
            mode = mode.next
            XCTAssertEqual(mode, expected)
        }
        XCTAssertEqual(Set(LessonLoopMode.allCases.map(\.systemImage)).count, 3)
        XCTAssertEqual(LessonLoopMode.allCases.map(\.title), ["不循环", "单句循环", "整篇循环"])
    }

    func testSentenceRepeatUsesHalfOpenEndAndNonzeroStart() throws {
        let range = try XCTUnwrap(LessonAudioRange(sentence: sentence(1_000, 2_000)))
        // end-1 仍属于当前句，end 以及已越过 end 都应回到 start，而不是整篇的 0。
        for position in [0, 999, 1_000, 1_999] {
            XCTAssertNil(LessonLoopMode.sentence.repeatTarget(at: position, durationMs: 5_000,
                                                             sentenceRange: range, playbackEndMs: 2_000))
        }
        for position in [2_000, 2_001, 5_000] {
            XCTAssertEqual(LessonLoopMode.sentence.repeatTarget(at: position, durationMs: 5_000,
                                                               sentenceRange: range, playbackEndMs: 2_000), 1_000)
        }
        XCTAssertNil(LessonLoopMode.off.repeatTarget(at: 2_000, durationMs: 5_000,
                                                    sentenceRange: range, playbackEndMs: nil))
    }

    func testMissingInvalidOrOutOfFileSentenceCannotRepeat() {
        // 无时间轴是降级暂停，不允许用猜测的时间区间循环，也不能沿用前一句的范围。
        for (start, end) in [(nil, nil), (nil, 100), (0, nil), (-1, 100), (100, 100), (200, 100),
                             (0, LessonProgress.maximumPositionMs + 1)] as [(Int?, Int?)] {
            let range = LessonAudioRange(sentence: sentence(start, end))
            XCTAssertNil(range)
            XCTAssertNil(LessonLoopMode.sentence.repeatTarget(at: 5_000, durationMs: 5_000,
                                                             sentenceRange: range, playbackEndMs: nil))
        }
        let outside = LessonAudioRange(sentence: sentence(5_000, 6_000))
        XCTAssertNil(outside?.clamped(to: 5_000))
        XCTAssertNil(LessonLoopMode.sentence.repeatTarget(at: 5_000, durationMs: 5_000,
                                                         sentenceRange: outside, playbackEndMs: nil))
    }

    func testSentenceEndClipsToMediaDurationWithoutCreatingZeroLengthLoop() throws {
        let range = try XCTUnwrap(LessonAudioRange(sentence: sentence(1_000, 8_000)))
        XCTAssertEqual(range.clamped(to: 5_000)?.endMs, 5_000)
        XCTAssertNil(range.clamped(to: 1_000))
        XCTAssertNil(range.clamped(to: 0))
        XCTAssertNil(LessonLoopMode.sentence.repeatTarget(at: 4_999, durationMs: 5_000,
                                                         sentenceRange: range, playbackEndMs: nil))
        XCTAssertEqual(LessonLoopMode.sentence.repeatTarget(at: 5_000, durationMs: 5_000,
                                                           sentenceRange: range, playbackEndMs: nil), 1_000)
    }

    func testWholeLessonLoopRespectsExplicitSentenceStop() {
        // autoNext=false 和听写都会提供 playbackEndMs；即使最后一句恰好到文件末尾也必须停。
        XCTAssertNil(LessonLoopMode.lesson.repeatTarget(at: 5_000, durationMs: 5_000,
                                                       sentenceRange: nil, playbackEndMs: 5_000))
        XCTAssertNil(LessonLoopMode.lesson.repeatTarget(at: 4_999, durationMs: 5_000,
                                                       sentenceRange: nil, playbackEndMs: nil))
        XCTAssertEqual(LessonLoopMode.lesson.repeatTarget(at: 5_000, durationMs: 5_000,
                                                         sentenceRange: nil, playbackEndMs: nil), 0)
    }

    private func sentence(_ start: Int?, _ end: Int?) -> LessonSentence {
        LessonSentence(text: "Example", translation: "例句", startMs: start, endMs: end)
    }
}

import XCTest
@testable import EnglishLearning

/// 验证语法练习单题卡片的翻页、待确认题强锁定以及选择题四态映射逻辑。
final class GrammarPresentationTests: XCTestCase {
    func testResolvedIndexClampsAndHonorsPendingExerciseLock() throws {
        let exercises = [
            try grammarDecode(GrammarExercise.self, grammarExercise("e1", type: "CHOICE", options: ["go", "went"])),
            try grammarDecode(GrammarExercise.self, grammarExercise("e2", type: "FILL")),
            try grammarDecode(GrammarExercise.self, grammarExercise("e3", type: "CORRECT"))
        ]

        // 越界下标会被安全钳制到 [0, count - 1]。
        XCTAssertEqual(GrammarExercisePager.resolvedIndex(current: -3, exercises: exercises, pendingExerciseId: nil), 0)
        XCTAssertEqual(GrammarExercisePager.resolvedIndex(current: 99, exercises: exercises, pendingExerciseId: nil), 2)
        XCTAssertEqual(GrammarExercisePager.resolvedIndex(current: 1, exercises: [], pendingExerciseId: nil), 0)

        // 若存在待确认提交，无论当前停在哪个题号，都必须强制锁定回待确认题。
        XCTAssertEqual(GrammarExercisePager.resolvedIndex(current: 0, exercises: exercises, pendingExerciseId: "e3"), 2)
        // 待确认 ID 不在列表中时退回钳制逻辑。
        XCTAssertEqual(GrammarExercisePager.resolvedIndex(current: 1, exercises: exercises, pendingExerciseId: "missing"), 1)
    }

    func testCanSwitchAndCyclicNavigation() {
        XCTAssertFalse(GrammarExercisePager.canSwitch(total: 1, pendingExerciseId: nil, submittingId: nil))
        XCTAssertTrue(GrammarExercisePager.canSwitch(total: 3, pendingExerciseId: nil, submittingId: nil))
        // 只要存在待确认提交或正在提交，就必须禁止切题。
        XCTAssertFalse(GrammarExercisePager.canSwitch(total: 3, pendingExerciseId: "e1", submittingId: nil))
        XCTAssertFalse(GrammarExercisePager.canSwitch(total: 3, pendingExerciseId: nil, submittingId: "e1"))

        // 下一题在末题之后循环回到第 1 题（下标 0）；上一题在首题之前回到末题。
        XCTAssertEqual(GrammarExercisePager.nextIndex(after: 0, total: 3), 1)
        XCTAssertEqual(GrammarExercisePager.nextIndex(after: 2, total: 3), 0)
        XCTAssertEqual(GrammarExercisePager.previousIndex(before: 0, total: 3), 2)
        XCTAssertEqual(GrammarExercisePager.previousIndex(before: 2, total: 3), 1)
        XCTAssertEqual(GrammarExercisePager.nextIndex(after: 0, total: 0), 0)
    }

    func testChoiceOptionStateMapping() throws {
        let correctAttempt = try grammarDecode(
            GrammarAttempt.self,
            grammarAttempt(answer: "went", correct: true)
        )
        let wrongAttempt = try grammarDecode(
            GrammarAttempt.self,
            grammarAttempt(answer: "go", correct: false)
        )

        // 未选任何选项时返回 unselected。
        XCTAssertEqual(
            GrammarExercisePager.choiceState(option: "went", currentAnswer: "", latestResult: nil),
            .unselected
        )
        // 选中但尚未提交时返回 selected，并且 isHighlighted 为 true。
        let selectedState = GrammarExercisePager.choiceState(option: "went", currentAnswer: "went", latestResult: nil)
        XCTAssertEqual(selectedState, .selected)
        XCTAssertTrue(selectedState.isHighlighted)

        // 提交并答对当前选中项：返回 submittedCorrect；未选项仍为 unselected。
        XCTAssertEqual(
            GrammarExercisePager.choiceState(option: "went", currentAnswer: "went", latestResult: correctAttempt),
            .submittedCorrect
        )
        XCTAssertEqual(
            GrammarExercisePager.choiceState(option: "go", currentAnswer: "went", latestResult: correctAttempt),
            .unselected
        )

        // 提交并答错当前选中项：返回 submittedWrong。
        XCTAssertEqual(
            GrammarExercisePager.choiceState(option: "go", currentAnswer: "go", latestResult: wrongAttempt),
            .submittedWrong
        )

        // 答错后用户改选了另一个选项准备重交：新选项应为普通 selected，而不是沿用旧的对错标记。
        XCTAssertEqual(
            GrammarExercisePager.choiceState(option: "went", currentAnswer: "went", latestResult: wrongAttempt),
            .selected
        )
    }
}

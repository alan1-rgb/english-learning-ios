import Foundation
import XCTest
@testable import EnglishLearning

/// 直接测试生产状态机，不依赖视图或真实等待；输入顺序和时刻都由测试明确指定。
final class MatchingGameTests: XCTestCase {
    func testColumnsKeepEveryIDAndNeverHaveIdenticalWholeOrder() {
        let items = matchingItems(12)
        for _ in 0..<30 {
            let game = MatchingGame(items: items, startedAt: 0)
            XCTAssertEqual(game.words.sorted { $0.id < $1.id }, items.sorted { $0.id < $1.id })
            XCTAssertEqual(Set(game.meanings.map(\.id)), Set(items.map(\.id)))
            XCTAssertNotEqual(game.words.map(\.id), game.meanings.map(\.id))
            XCTAssertEqual(game.words.count, 12)
            XCTAssertEqual(game.meanings.count, 12)
        }
    }

    func testSameSideCanToggleAndReplaceSelectionWithoutCountingAttempts() {
        var game = MatchingGame(items: matchingItems(), startedAt: 100)
        game.selectWord("1", at: 101)
        XCTAssertEqual(game.selectedWordID, "1")
        game.selectWord("1", at: 102)
        XCTAssertNil(game.selectedWordID)
        game.selectWord("1", at: 103)
        game.selectWord("2", at: 104)
        XCTAssertEqual(game.selectedWordID, "2")
        XCTAssertEqual(game.mistakes, 0)
        XCTAssertTrue(game.matchedIDs.isEmpty)

        var meaningFirst = MatchingGame(items: matchingItems(), startedAt: 100)
        meaningFirst.selectMeaning("1", at: 101)
        meaningFirst.selectMeaning("1", at: 102)
        XCTAssertNil(meaningFirst.selectedMeaningID)
        meaningFirst.selectMeaning("1", at: 103)
        meaningFirst.selectMeaning("2", at: 104)
        XCTAssertEqual(meaningFirst.selectedMeaningID, "2")
    }

    func testSuccessWorksFromEitherSideAndMatchedCardsCannotBeReused() {
        var game = MatchingGame(items: matchingItems(), startedAt: 0)
        game.selectMeaning("1", at: 1)
        game.selectWord("1", at: 2)
        XCTAssertEqual(game.matchedIDs, Set(["1"]))
        XCTAssertNil(game.selectedWordID)
        XCTAssertNil(game.selectedMeaningID)
        XCTAssertEqual(game.mistakes, 0)
        game.selectWord("1", at: 3)
        game.selectMeaning("1", at: 4)
        XCTAssertNil(game.selectedWordID)
        XCTAssertNil(game.selectedMeaningID)
        game.selectWord("2", at: 5)
        game.selectMeaning("2", at: 6)
        XCTAssertEqual(game.matchedIDs, Set(["1", "2"]))
        XCTAssertFalse(game.isComplete)
    }

    func testMismatchCountsOnceClearsSelectionsAndDoesNotLockNextAttempt() throws {
        var game = MatchingGame(items: matchingItems(), startedAt: 0)
        game.selectWord("1", at: 1)
        game.selectMeaning("2", at: 2)
        XCTAssertEqual(game.mistakes, 1)
        XCTAssertTrue(game.matchedIDs.isEmpty)
        XCTAssertNil(game.selectedWordID)
        XCTAssertNil(game.selectedMeaningID)
        let mismatch = try XCTUnwrap(game.mismatch)
        XCTAssertEqual(mismatch.wordID, "1")
        XCTAssertEqual(mismatch.meaningID, "2")
        // 错误高亮尚未消失就再次点击，也必须能马上完成正确配对。
        game.selectMeaning("1", at: 2.01)
        game.selectWord("1", at: 2.02)
        XCTAssertEqual(game.matchedIDs, Set(["1"]))
        XCTAssertEqual(game.mistakes, 1)
        XCTAssertNil(game.mismatch)
    }

    func testStaleFeedbackCleanupCannotEraseNewMismatch() throws {
        var game = MatchingGame(items: matchingItems(), startedAt: 0)
        game.selectWord("1", at: 1)
        game.selectMeaning("2", at: 1)
        let oldID = try XCTUnwrap(game.mismatch?.id)
        game.selectWord("3", at: 2)
        game.selectMeaning("4", at: 2)
        let newID = try XCTUnwrap(game.mismatch?.id)
        XCTAssertNotEqual(oldID, newID)
        game.clearMismatch(id: oldID)
        XCTAssertEqual(game.mismatch?.id, newID)
        game.clearMismatch(id: newID)
        XCTAssertNil(game.mismatch)
        XCTAssertEqual(game.mistakes, 2, "消除提示不应清掉错误统计")
    }

    func testMatchingUsesIDNotEqualDisplayText() {
        // 正常后端会去重释义。这里故意同文不同 ID，证明判分不是靠字符串相同碰巧通过。
        let items = [MatchingItem(id: "1", word: "one", meaning: "相同释义"),
                     MatchingItem(id: "2", word: "two", meaning: "相同释义")]
        var game = MatchingGame(items: items, startedAt: 0)
        game.selectWord("1", at: 1)
        game.selectMeaning("2", at: 1)
        XCTAssertEqual(game.mistakes, 1)
        XCTAssertTrue(game.matchedIDs.isEmpty)
    }

    func testCompletionFreezesExactTimeAndIgnoresFurtherTaps() {
        var game = MatchingGame(items: matchingItems(), startedAt: 100)
        XCTAssertEqual(game.timeText(at: 100.99), "00:00")
        XCTAssertEqual(game.timeText(at: 160.99), "01:00")
        for id in matchingItems().map(\.id) {
            game.selectWord(id, at: 165)
            game.selectMeaning(id, at: 165.75)
        }
        XCTAssertTrue(game.isComplete)
        XCTAssertEqual(game.finishedAt, 165.75)
        XCTAssertEqual(game.elapsed(at: 500), 65.75, accuracy: 0.0001)
        XCTAssertEqual(game.timeText(at: 500), "01:05")
        let completed = game
        game.selectWord("1", at: 600)
        game.selectMeaning("2", at: 600)
        XCTAssertEqual(game, completed)
    }

    func testUnknownCardsAndEmptyRoundCannotProduceFakeCompletionOrErrors() {
        var game = MatchingGame(items: matchingItems(), startedAt: 100)
        game.selectWord("unknown", at: 101)
        game.selectMeaning("unknown", at: 102)
        XCTAssertNil(game.selectedWordID)
        XCTAssertNil(game.selectedMeaningID)
        XCTAssertEqual(game.mistakes, 0)
        XCTAssertEqual(game.elapsed(at: 99), 0)
        let empty = MatchingGame(items: [], startedAt: 0)
        XCTAssertFalse(empty.isComplete)
        XCTAssertNil(empty.finishedAt)
    }
}

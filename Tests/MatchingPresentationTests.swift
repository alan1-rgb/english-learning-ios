import XCTest
@testable import EnglishLearning

/// 验证词汇配对卡片四态优先级、2 列网格成对组装以及底部提示状态文案。
final class MatchingPresentationTests: XCTestCase {
    func testRowsPreserveOriginalShuffledOrder() {
        let game = MatchingGame(items: matchingItems(4), startedAt: 10)
        let rows = MatchingCardPresentation.rows(for: game)

        // 逐行成对后的单词列与释义列必须与状态机原本洗牌顺序完全一致。
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.map(\.word), game.words)
        XCTAssertEqual(rows.map(\.meaning), game.meanings)
        XCTAssertEqual(rows.map(\.index), [0, 1, 2, 3])
    }

    func testCardVisualStatesAndPriority() {
        var game = MatchingGame(items: matchingItems(4), startedAt: 10)

        // 初始所有卡片都是默认态，底部显示进行中引导语。
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "1", isWord: true, game: game), .normal)
        XCTAssertEqual(MatchingCardPresentation.statusHint(for: game), .playing("点击英文单词和对应的中文释义"))

        // 选中左列第 1 词：该单词卡为 selected，右列同 ID 释义卡仍为 normal。
        game.selectWord("1", at: 11)
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "1", isWord: true, game: game), .selected)
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "1", isWord: false, game: game), .normal)

        // 点击错误释义 "2"：两张错配卡进入 mistaken，底部切换为错配提示。
        game.selectMeaning("2", at: 12)
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "1", isWord: true, game: game), .mistaken)
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "2", isWord: false, game: game), .mistaken)
        XCTAssertEqual(MatchingCardPresentation.statusHint(for: game), .mismatch("这两个不匹配，请再试一次"))

        // 错配提示 800ms 内仍允许立即重选：若选中了错配词 "1"，在错配清除前仍优先显示 mistaken；
        // 配对成功后立即进入 matched（最高优先级）。
        game.selectWord("1", at: 13)
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "1", isWord: true, game: game), .mistaken)
        game.selectMeaning("1", at: 14)
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "1", isWord: true, game: game), .matched)
        XCTAssertEqual(MatchingCardPresentation.state(itemID: "1", isWord: false, game: game), .matched)
    }

    func testCompleteStatusHintAfterAllPairsMatched() {
        var game = MatchingGame(items: matchingItems(2), startedAt: 0)
        game.selectWord("1", at: 1)
        game.selectMeaning("1", at: 2)
        game.selectWord("2", at: 3)
        game.selectMeaning("2", at: 4)

        XCTAssertTrue(game.isComplete)
        XCTAssertEqual(MatchingCardPresentation.statusHint(for: game), .complete("全部匹配成功！"))
    }
}

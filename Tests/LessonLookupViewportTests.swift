import UIKit
import XCTest
@testable import EnglishLearning

/// 验证关闭查词恢复像素位置；这些测试不创建播放器，防止将滚动行为和播放进度混在一起。
@MainActor
final class LessonLookupViewportTests: XCTestCase {
    func testCoveredSelectionTemporarilyMovesAndRestoresExactOffsetAndInsets() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        scroll.contentSize = CGSize(width: 320, height: 1200)
        scroll.contentInset = UIEdgeInsets(top: 3, left: 0, bottom: 17, right: 0)
        scroll.contentOffset = CGPoint(x: 0, y: 123.5)
        let originalOffset = scroll.contentOffset
        let originalInsets = scroll.contentInset
        let viewport = LessonLookupViewport()
        viewport.scrollView = scroll
        viewport.reveal(selection: CGRect(x: 10, y: 430, width: 280, height: 40),
                        above: CGRect(x: 0, y: 350, width: 320, height: 250))
        XCTAssertEqual(scroll.contentOffset.y, originalOffset.y + 142)
        XCTAssertGreaterThan(scroll.contentInset.bottom, originalInsets.bottom)
        viewport.restore()
        XCTAssertEqual(scroll.contentOffset, originalOffset)
        XCTAssertEqual(scroll.contentInset, originalInsets)
        // 重复关闭或离页只清理一次，不会再次改变已恢复的位置。
        viewport.restore()
        XCTAssertEqual(scroll.contentOffset, originalOffset)
    }

    func testVisibleSelectionDoesNotMoveAndRepeatedRevealKeepsOriginalBookmark() {
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 600))
        scroll.contentSize = CGSize(width: 320, height: 1800)
        scroll.contentOffset = CGPoint(x: 0, y: 200)
        let viewport = LessonLookupViewport()
        viewport.scrollView = scroll
        let card = CGRect(x: 0, y: 350, width: 320, height: 250)
        viewport.reveal(selection: CGRect(x: 0, y: 100, width: 300, height: 40), above: card)
        XCTAssertEqual(scroll.contentOffset.y, 200)
        XCTAssertEqual(scroll.contentInset, .zero)
        viewport.reveal(selection: CGRect(x: 0, y: 400, width: 300, height: 40), above: card)
        XCTAssertGreaterThan(scroll.contentOffset.y, 200)
        viewport.restore()
        XCTAssertEqual(scroll.contentOffset.y, 200, "多次扩选必须恢复最初打开时的位置")
        XCTAssertEqual(scroll.contentInset, .zero)
    }
}

import XCTest
@testable import EnglishLearning

/// 保留一个有实际断言的单元测试入口，未来业务测试可在此 target 下继续添加。
final class EnglishLearningTests: XCTestCase {
    func testRootTabsHaveExpectedOrderAndUniqueIdentifiers() {
        // 验证导航的公开约定，防止误加第六个入口或重复 ID 导致 SwiftUI 视图识别异常。
        let tabs = AppTab.allCases
        XCTAssertEqual(tabs.map(\.title), ["首页", "学习", "课文", "对话", "词典"])
        XCTAssertEqual(Set(tabs.map(\.id)).count, 5)
    }
}

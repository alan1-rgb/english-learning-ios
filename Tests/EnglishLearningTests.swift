import XCTest
@testable import EnglishLearning

/// 保留一个有实际断言的单元测试入口，未来业务测试可在此 target 下继续添加。
final class EnglishLearningTests: XCTestCase {
    func testRootTabsHaveExpectedOrderAndUniqueIdentifiers() {
        // TabView 的 tag 与胶囊按钮都使用同一个枚举；同时锁定身份和标题，避免标题正确却切错页。
        // 完整顺序断言也保证聊天居中、“我的”最右，并防止词典重新占用底部入口。
        let tabs = AppTab.allCases
        XCTAssertEqual(tabs, [.home, .study, .chat, .lessons, .me])
        XCTAssertEqual(tabs.map(\.title), ["首页", "学习", "聊天", "课文", "我的"])
        XCTAssertEqual(tabs.map(\.id), ["home", "study", "chat", "lessons", "me"])
        XCTAssertEqual(Set(tabs.map(\.id)).count, 5)
    }
}

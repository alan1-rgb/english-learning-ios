import XCTest
@testable import EnglishLearning

/// 检查界面实际使用的入口配置，不访问后端；真正的导航栈返回交互仍需在模拟器验收。
final class AppNavigationTests: XCTestCase {
    func testHomeSearchOpensDictionary() {
        // 首页查词必须进入完整词典路由，不能误接到生词笔记本或历史占位页。
        let entry = AppNavigationEntry.homeDictionary
        XCTAssertEqual(entry.title, "查词")
        XCTAssertEqual(entry.route, .dictionary)
        XCTAssertEqual(entry.id, "dictionary")
    }

    func testMeEntriesHaveExpectedOrderAndUniqueIdentifiers() {
        let entries = AppNavigationEntry.meEntries
        XCTAssertEqual(entries.map(\.title), ["学习历史", "学习统计", "我的生词", "导入提示", "离线内容", "设置"])
        XCTAssertEqual(Set(entries.map(\.id)).count, 6)
    }

    func testEveryMeEntryOpensItsExpectedRoute() {
        // 逐个按用户看到的标题核对目标；“我的生词”复用 Notebook，历史未合入时明确走占位路由。
        // 导入和离线入口只打开说明页，不能误接成统计、设置或任何执行操作的入口。
        let expected: [(String, AppRoute)] = [
            ("学习历史", .learningHistoryPlaceholder),
            ("学习统计", .statistics),
            ("我的生词", .notebook),
            ("导入提示", .importHelp),
            ("离线内容", .offlineStatus),
            ("设置", .settings)
        ]
        for (title, route) in expected {
            let matches = AppNavigationEntry.meEntries.filter { $0.title == title }
            XCTAssertEqual(matches.count, 1, "入口应存在且仅出现一次：\(title)")
            XCTAssertEqual(matches.first?.route, route, "入口路由错误：\(title)")
        }
    }
}

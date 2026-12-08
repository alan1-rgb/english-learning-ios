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
        // 标题是用户实际看到的入口名称；改为“生词本”后，顺序和原有路由标识仍应保持不变。
        let entries = AppNavigationEntry.meEntries
        XCTAssertEqual(entries.map(\.title), ["学习历史", "学习统计", "生词本", "导入提示", "离线内容", "设置"])
        XCTAssertEqual(Set(entries.map(\.id)).count, 6)
        // 学习历史也复用同一个入口名称，防止仅修改“我的”后留下旧的“我的生词”文案。
        let historyNotebook = AppNavigationEntry.learningHistoryEntries.first { $0.route == .notebook }
        XCTAssertEqual(historyNotebook?.title, "生词本")
    }

    func testEveryMeEntryOpensItsExpectedRoute() {
        // 逐个按用户看到的标题核对目标；“生词本”复用 Notebook，学习历史进入真实列表页。
        // 导入和离线入口只打开说明页，不能误接成统计、设置或任何执行操作的入口。
        let expected: [(String, AppRoute)] = [
            ("学习历史", .learningHistory),
            ("学习统计", .statistics),
            ("生词本", .notebook),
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

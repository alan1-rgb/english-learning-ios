import XCTest
@testable import EnglishLearning

/// 检查界面实际使用的入口配置与三分组结构，不访问后端；真正的导航栈返回交互仍需在模拟器验收。
final class AppNavigationTests: XCTestCase {
    func testHomeSearchOpensDictionary() {
        // 首页查词必须进入完整词典路由，不能误接到生词笔记本或历史占位页。
        let entry = AppNavigationEntry.homeDictionary
        XCTAssertEqual(entry.title, "查词")
        XCTAssertEqual(entry.route, .dictionary)
        XCTAssertEqual(entry.id, "dictionary")
    }

    func testMeSectionsAndEntriesHaveExpectedOrderAndUniqueIdentifiers() {
        // “我的”严格按原型拆分为“学习记录 / 内容管理 / 系统”三组，并补齐词书管理与“偏好设置”文案。
        let sections = AppNavigationEntry.meSections
        XCTAssertEqual(sections.map(\.title), ["学习记录", "内容管理", "系统"])
        XCTAssertEqual(sections.map { $0.entries.map(\.title) }, [
            ["学习历史", "学习统计", "生词本"],
            ["词书管理", "离线内容", "导入提示"],
            ["偏好设置"]
        ])

        let entries = AppNavigationEntry.meEntries
        XCTAssertEqual(entries, sections.flatMap(\.entries), "扁平入口列表应与三分组展开结果完全一致")
        XCTAssertEqual(entries.map(\.title), [
            "学习历史", "学习统计", "生词本",
            "词书管理", "离线内容", "导入提示",
            "偏好设置"
        ])
        XCTAssertEqual(Set(entries.map(\.id)).count, 7)

        // 学习历史也复用同一个“生词本”名称，防止仅修改“我的”后留下旧文案。
        let historyNotebook = AppNavigationEntry.learningHistoryEntries.first { $0.route == .notebook }
        XCTAssertEqual(historyNotebook?.title, "生词本")
    }

    func testEveryMeEntryOpensItsExpectedRoute() {
        // 逐个按用户看到的标题核对目标：词书管理进入 .wordbook，生词本继续复用 Notebook，学习历史进入真实历史页。
        let expected: [(String, AppRoute)] = [
            ("学习历史", .learningHistory),
            ("学习统计", .statistics),
            ("生词本", .notebook),
            ("词书管理", .wordbook),
            ("离线内容", .offlineStatus),
            ("导入提示", .importHelp),
            ("偏好设置", .settings)
        ]
        for (title, route) in expected {
            let matches = AppNavigationEntry.meEntries.filter { $0.title == title }
            XCTAssertEqual(matches.count, 1, "入口应存在且仅出现一次：\(title)")
            XCTAssertEqual(matches.first?.route, route, "入口路由错误：\(title)")
        }
    }

    func testOfflineAndImportExposeRealSheetNoticesWhileOtherRoutesNavigateDirectly() {
        // 离线内容与导入提示在“我的”页弹出底部说明 Sheet，且说明文案保持真实业务口径。
        XCTAssertEqual(AppRoute.offlineStatus.noticeContent?.title, "离线内容")
        XCTAssertTrue(AppRoute.offlineStatus.noticeContent?.message.contains("离线下载暂未开放") == true)
        XCTAssertEqual(AppRoute.importHelp.noticeContent?.title, "导入提示")
        XCTAssertTrue(AppRoute.importHelp.noticeContent?.message.contains("Web 端") == true)

        // 其余真实功能入口不应被当成说明弹层拦截。
        for route in [AppRoute.dictionary, .learningHistory, .statistics, .notebook, .wordbook, .settings] {
            XCTAssertNil(route.noticeContent, "功能入口不应拦截为说明弹层：\(route.rawValue)")
        }
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 使用真实账号仓库组装页面数据，覆盖“存储已有记录但页面组装丢失”的回归。
@MainActor
final class LearningHistoryPresentationTests: XCTestCase {
    func testRowsPreserveRecentOrderTitlesAndNavigationIDs() throws {
        let store = try makeStore()
        store.activate(username: "alice", token: "alice-token")
        store.record(lesson("10", courseId: "7", title: "第一课", completed: true), generation: store.generation)
        store.record(lesson("20", courseId: "8", title: "第二课", completed: false), generation: store.generation)

        let page = LearningHistoryPresentation(entries: store.entries)
        XCTAssertEqual(page.rows.map(\.id), ["20", "10"])
        XCTAssertEqual(page.rows.map(\.courseId), ["8", "7"], "点进课文必须保留正确的课程上下文")
        XCTAssertEqual(page.rows.map(\.title), ["第二课", "第一课"])
        XCTAssertEqual(page.rows.map(\.statusText), ["学习中", "已完成"])
        XCTAssertNil(page.emptyMessage)
    }

    func testUnknownAndOutdatedProgressAreNotPresentedAsLearning() {
        let missing = lesson("10")
        let outdated = LessonDetail(id: "20", courseId: "7", title: "更新后的课文", version: 2,
                                    sentences: [], progress: LessonProgress(
                                        contentVersion: 1, sentenceIndex: 0, positionMs: 0, completed: true
                                    ))
        // 已完成的旧版本和没有进度的课文都属于未知，不能凭“曾经打开”推断学习状态。
        let page = LearningHistoryPresentation(entries: [missing, outdated].map { LessonHistoryEntry(lesson: $0) })
        XCTAssertEqual(page.rows.map(\.statusText), ["仅打开过，无进度快照", "仅打开过，无进度快照"])
        XCTAssertNil(page.emptyMessage, "未知进度仍是有效的打开记录，不应被过滤为空")
    }

    func testEmptyHistoryHasGuidanceAndOpeningLessonRemovesEmptyState() throws {
        let store = try makeStore()
        store.activate(username: "alice", token: "token")
        let empty = LearningHistoryPresentation(entries: store.entries)
        XCTAssertTrue(empty.rows.isEmpty)
        XCTAssertEqual(empty.emptyMessage, "本机还没有打开记录。打开课文后，会在这里留下继续学习的入口。")
        // 与页面一样在仓库改变后重新组装；不用重建仓库或重新登录才能看到新记录。
        store.record(lesson("10"), generation: store.generation)
        let opened = LearningHistoryPresentation(entries: store.entries)
        XCTAssertEqual(opened.rows.map(\.id), ["10"])
        XCTAssertNil(opened.emptyMessage)
        store.reset()
        XCTAssertNotNil(LearningHistoryPresentation(entries: store.entries).emptyMessage)
    }

    func testReopeningUpdatesTheVisibleSnapshotWithoutDuplicatingRows() throws {
        let store = try makeStore()
        store.activate(username: "alice", token: "token")
        store.record(lesson("10", title: "原标题", completed: false), generation: store.generation)
        store.record(lesson("20"), generation: store.generation)
        store.record(lesson("10", title: "新标题", completed: true), generation: store.generation)
        let page = LearningHistoryPresentation(entries: store.entries)
        XCTAssertEqual(page.rows.map(\.id), ["10", "20"])
        XCTAssertEqual(page.rows.first?.title, "新标题")
        XCTAssertEqual(page.rows.first?.statusText, "已完成")
    }

    func testPresentationIncludesAllHundredRecentEntries() throws {
        let store = try makeStore()
        store.activate(username: "alice", token: "token")
        for id in 1...105 {
            store.record(lesson(String(id)), generation: store.generation)
        }
        // 历史页不能像首页的“继续学习”一样只显示第一条，也不能再次反转仓库顺序。
        let page = LearningHistoryPresentation(entries: store.entries)
        XCTAssertEqual(page.rows.count, 100)
        XCTAssertEqual(page.rows.map(\.id), (6...105).reversed().map { String($0) })
    }

    func testAccountSwitchShowsOnlyCurrentAccountAndRejectsLateOldWrite() throws {
        let store = try makeStore()
        store.activate(username: "alice", token: "alice-token")
        let oldGeneration = store.generation
        store.record(lesson("10", title: "A 的课文", completed: true), generation: oldGeneration)
        store.activate(username: "bob", token: "bob-token")
        let empty = LearningHistoryPresentation(entries: store.entries)
        XCTAssertTrue(empty.rows.isEmpty)
        XCTAssertNotNil(empty.emptyMessage)
        store.record(lesson("20", title: "A 的迟到请求"), generation: oldGeneration)
        XCTAssertTrue(LearningHistoryPresentation(entries: store.entries).rows.isEmpty)
        // 两个账号故意使用相同课文 ID，验证标题和完成状态也按账号隔离。
        store.record(lesson("10", title: "B 的课文", completed: false), generation: store.generation)
        let bob = LearningHistoryPresentation(entries: store.entries)
        XCTAssertEqual(bob.rows.map(\.title), ["B 的课文"])
        XCTAssertEqual(bob.rows.map(\.statusText), ["学习中"])
        store.activate(username: "alice", token: "alice-new-token")
        let alice = LearningHistoryPresentation(entries: store.entries)
        XCTAssertEqual(alice.rows.map(\.title), ["A 的课文"])
        XCTAssertEqual(alice.rows.map(\.statusText), ["已完成"])
    }

    func testFeatureEntriesReuseNotebookAndStatisticsRoutes() {
        // 生词本改名后，历史页入口仍须指向 Notebook；不能因名称相近而改接词书管理页。
        let entries = AppNavigationEntry.learningHistoryEntries
        XCTAssertEqual(entries.map(\.title), ["生词本", "学习统计"])
        XCTAssertEqual(entries.map(\.route), [.notebook, .statistics])
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
    }

    func testFilterControlsSectionVisibilityAndLessonEmptyState() {
        // 验证四段筛选顺序严格对齐原型：全部 / 课文 / 单词 / 对话。
        XCTAssertEqual(LearningHistoryFilter.allCases.map(\.title), ["全部", "课文", "单词", "对话"])

        let emptyPage = LearningHistoryPresentation(entries: [])
        XCTAssertTrue(emptyPage.showsLessons(for: .all))
        XCTAssertTrue(emptyPage.showsWords(for: .all))
        XCTAssertTrue(emptyPage.showsChat(for: .all))
        XCTAssertTrue(emptyPage.showsLessonEmptyState(for: .all))

        XCTAssertTrue(emptyPage.showsLessons(for: .lessons))
        XCTAssertFalse(emptyPage.showsWords(for: .lessons))
        XCTAssertFalse(emptyPage.showsChat(for: .lessons))
        XCTAssertTrue(emptyPage.showsLessonEmptyState(for: .lessons))

        XCTAssertFalse(emptyPage.showsLessons(for: .words))
        XCTAssertTrue(emptyPage.showsWords(for: .words))
        XCTAssertFalse(emptyPage.showsChat(for: .words))
        XCTAssertFalse(emptyPage.showsLessonEmptyState(for: .words))

        XCTAssertFalse(emptyPage.showsLessons(for: .chat))
        XCTAssertFalse(emptyPage.showsWords(for: .chat))
        XCTAssertTrue(emptyPage.showsChat(for: .chat))
        XCTAssertFalse(emptyPage.showsLessonEmptyState(for: .chat))

        // 只要存在至少一条本机课文记录，所有筛选态下都不应再展示空课文引导。
        let nonEmptyPage = LearningHistoryPresentation(entries: [LessonHistoryEntry(lesson: lesson("10"))])
        for filter in LearningHistoryFilter.allCases {
            XCTAssertFalse(nonEmptyPage.showsLessonEmptyState(for: filter))
        }
    }

    /// 每个测试创建独立 UserDefaults 空间，测试结束时清理，避免污染用户真实历史。
    private func makeStore() throws -> LessonHistoryStore {
        let suite = "LearningHistoryPresentationTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return LessonHistoryStore(defaults: defaults, origin: "https://history.example.invalid")
    }

    /// completed 不传时保留“未知进度”，明确区分没有进度与已存在但未完成的进度。
    private func lesson(_ id: String, courseId: String = "7", title: String = "课文",
                        completed: Bool? = nil) -> LessonDetail {
        LessonDetail(id: id, courseId: courseId, title: title, version: 1, sentences: [],
                     progress: completed.map {
                         LessonProgress(contentVersion: 1, sentenceIndex: 0, positionMs: 0, completed: $0)
                     })
    }
}

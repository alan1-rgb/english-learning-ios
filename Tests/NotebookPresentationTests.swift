import XCTest
@testable import EnglishLearning

/// 校验生词本纯展示逻辑：分节标题、闪卡入口可见性、音标格式化与空态说明。
/// 这些规则独立于 SwiftUI 视图树，可以直接用单元测试锁住边界条件。
final class NotebookPresentationTests: XCTestCase {
    func testSectionTitleCoversUnloadedLoadedAllAndPaginatedStates() {
        // 首次加载完成前，只展示当前分类名，避免提前出现“共 0 词”误导用户。
        XCTAssertEqual(
            NotebookPresentation.sectionTitle(filter: .favorite, loadedCount: 0, hasLoaded: false, hasMore: false),
            "生词"
        )
        XCTAssertEqual(
            NotebookPresentation.sectionTitle(filter: .mistaken, loadedCount: 0, hasLoaded: false, hasMore: true),
            "错词"
        )

        // 服务端已返回空游标（hasMore == false）时，可以确切展示“共 N 词”。
        XCTAssertEqual(
            NotebookPresentation.sectionTitle(filter: .favorite, loadedCount: 0, hasLoaded: true, hasMore: false),
            "共 0 词"
        )
        XCTAssertEqual(
            NotebookPresentation.sectionTitle(filter: .mastered, loadedCount: 12, hasLoaded: true, hasMore: false),
            "共 12 词"
        )

        // 仍有下一页游标（hasMore == true）时，只报“已加载 N 词”，不虚报总数。
        XCTAssertEqual(
            NotebookPresentation.sectionTitle(filter: .favorite, loadedCount: 50, hasLoaded: true, hasMore: true),
            "已加载 50 词"
        )
        XCTAssertEqual(
            NotebookPresentation.sectionTitle(filter: .mistaken, loadedCount: 0, hasLoaded: true, hasMore: true),
            "已加载 0 词"
        )
    }

    func testShowsPracticeEntryFollowsFilterSupportAndAvailability() {
        // 生词/错词只要当前有词或仍有下一页游标，就显示“闪卡学习 >”入口。
        XCTAssertTrue(NotebookPresentation.showsPracticeEntry(filter: .favorite, loadedCount: 1, hasMore: false))
        XCTAssertTrue(NotebookPresentation.showsPracticeEntry(filter: .favorite, loadedCount: 0, hasMore: true))
        XCTAssertTrue(NotebookPresentation.showsPracticeEntry(filter: .mistaken, loadedCount: 3, hasMore: false))
        XCTAssertTrue(NotebookPresentation.showsPracticeEntry(filter: .mistaken, loadedCount: 0, hasMore: true))

        // 生词/错词已经加载到底且为 0 词时，按原型隐藏“闪卡学习 >”。
        XCTAssertFalse(NotebookPresentation.showsPracticeEntry(filter: .favorite, loadedCount: 0, hasMore: false))
        XCTAssertFalse(NotebookPresentation.showsPracticeEntry(filter: .mistaken, loadedCount: 0, hasMore: false))

        // “已掌握”受业务规则约束不提供批量练习，无论是否有词或游标都恒为 false。
        XCTAssertFalse(NotebookPresentation.showsPracticeEntry(filter: .mastered, loadedCount: 10, hasMore: false))
        XCTAssertFalse(NotebookPresentation.showsPracticeEntry(filter: .mastered, loadedCount: 0, hasMore: true))
    }

    func testFormattedPhoneticWrapsPlainPhoneticWithoutDoubleWrapping() {
        // 普通音标自动补齐成 `/.../`。
        XCTAssertEqual(NotebookPresentation.formattedPhonetic("kəʊst"), "/kəʊst/")
        XCTAssertEqual(NotebookPresentation.formattedPhonetic("  ˈdʒɜːni  "), "/ˈdʒɜːni/")

        // 已经带斜杠或中括号的音标原样保留，不重复包裹。
        XCTAssertEqual(NotebookPresentation.formattedPhonetic("/briːz/"), "/briːz/")
        XCTAssertEqual(NotebookPresentation.formattedPhonetic("[ˈsʌnraɪz]"), "[ˈsʌnraɪz]")

        // nil 或纯空白返回 nil，列表行据此直接省略音标而不显示“暂无音标”。
        XCTAssertNil(NotebookPresentation.formattedPhonetic(nil))
        XCTAssertNil(NotebookPresentation.formattedPhonetic("   \n\t  "))
    }

    func testEmptySubtitleCoversAllFilters() {
        // 默认生词页签精确对齐原型空态引导语。
        XCTAssertEqual(
            NotebookPresentation.emptySubtitle(for: .favorite),
            "查词时点收藏，或在闪卡中标记重来。"
        )
        XCTAssertFalse(NotebookPresentation.emptySubtitle(for: .mistaken).isEmpty)
        XCTAssertFalse(NotebookPresentation.emptySubtitle(for: .mastered).isEmpty)
    }
}

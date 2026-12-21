import Foundation
import XCTest
@testable import EnglishLearning

/// 覆盖 P1 首页与练习中心新增的纯逻辑规则：
/// 1. 首页导航栈各子页对应的底栏高亮归属（HomePage.tab）；
/// 2. 快捷练习 / 专项练习网格在常规字号与辅助大字号下的布局计算（PracticeGridLayout）；
/// 3. 首页「开始今日学习」（StudyModel.startToday）的重置行为与待提交互斥保护；
/// 4. 练习中心复用的当前聊天会话记录（ChatListModel.didOpenConversation）对已删除 ID 的防护。
@MainActor
final class HomeRoutingTests: XCTestCase {
    func testHomePageTabHighlightsMatchPrototypeOwnership() {
        // 首页栈推入二级/三级页时，底部 Tab 不切换栈本身，只把对应归属的 Tab 胶囊高亮。
        // 下面逐项核对每个 HomePage 分支以及全部 AppRoute，防止后续新增页面漏配归属。
        let cases: [(HomePage, AppTab)] = [
            (.practice, .home),
            (.grammar, .home),
            (.matching, .home),
            (.app(.dictionary), .study),
            (.app(.notebook), .study),
            (.app(.learningHistory), .me),
            (.app(.statistics), .me),
            (.app(.importHelp), .me),
            (.app(.offlineStatus), .me),
            (.app(.settings), .me),
            (.catalog("course-1"), .lessons),
            (.reader(id: "lesson-1", course: "course-1", title: "课程一", blind: false), .lessons),
            (.reader(id: "lesson-1", course: "course-1", title: "课程一", blind: true), .lessons),
            (.dictation("lesson-1"), .lessons),
            (.speaking, .chat),
            (.chat(nil), .chat),
            (.chat("conv-1"), .chat)
        ]

        for (page, expectedTab) in cases {
            XCTAssertEqual(page.tab, expectedTab, "页面 \(page) 对应的底栏高亮应为 \(expectedTab)")
        }
    }

    func testPracticeGridLayoutAdaptsColumnsSpacingAndHeights() {
        // 首页快捷练习：无论常规还是辅助大字号都保持 4 列紧凑网格。
        let homeRegular = PracticeGridLayout(expanded: false, large: false)
        XCTAssertEqual(homeRegular.columns, 4)
        XCTAssertEqual(homeRegular.spacing, 8)
        XCTAssertEqual(homeRegular.minimumHeight, 88)
        XCTAssertEqual(homeRegular.tileSize, 39)

        let homeLarge = PracticeGridLayout(expanded: false, large: true)
        XCTAssertEqual(homeLarge.columns, 4)
        XCTAssertEqual(homeLarge.spacing, 8)
        XCTAssertEqual(homeLarge.minimumHeight, 88)
        XCTAssertEqual(homeLarge.tileSize, 39)

        // 练习中心专项练习：常规字号 2x2 大卡（120pt），辅助大字号自动折成单列（62pt）防裁切。
        let practiceRegular = PracticeGridLayout(expanded: true, large: false)
        XCTAssertEqual(practiceRegular.columns, 2)
        XCTAssertEqual(practiceRegular.spacing, 12)
        XCTAssertEqual(practiceRegular.minimumHeight, 120)
        XCTAssertEqual(practiceRegular.tileSize, 46)

        let practiceLarge = PracticeGridLayout(expanded: true, large: true)
        XCTAssertEqual(practiceLarge.columns, 1)
        XCTAssertEqual(practiceLarge.spacing, 12)
        XCTAssertEqual(practiceLarge.minimumHeight, 62)
        XCTAssertEqual(practiceLarge.tileSize, 46)
    }

    func testStudyStartTodayResetsToFirstFlashcardAndSwitchesScopeFromDue() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let study = StudyModel(service: studyTestService(harness))

        // 场景 A：已在今日队列里浏览到第 2 张词、切到拼写并输入了未核对草稿。
        await study.loadIfNeeded()
        await study.navigate(.next)
        XCTAssertEqual(study.currentCard?.wordId, "102")
        study.changeMode(.spelling)
        study.updateAnswer("draft")

        // 点首页「开始今日学习」应切回闪卡模式并回到第一张未评分卡片（101），同时清理旧交互状态。
        study.startToday()
        XCTAssertEqual(study.scope, .all)
        XCTAssertEqual(study.mode, .flashcard)
        XCTAssertEqual(study.currentCard?.wordId, "101")
        XCTAssertFalse(study.isFlipped)
        XCTAssertEqual(study.answer, "")

        // 场景 B：当前停留在「到期复习」范围，点「开始今日学习」应切回 .all 范围准备重新拉取今日队列。
        study.open(scope: .due)
        await study.loadIfNeeded()
        XCTAssertEqual(study.scope, .due)
        XCTAssertEqual(study.currentCard?.wordId, "201")

        study.startToday()
        XCTAssertEqual(study.scope, .all)
        XCTAssertEqual(study.mode, .flashcard)
        XCTAssertFalse(study.hasLoaded, "从到期复习切回今日范围后应清空旧范围缓存，等待学习页加载今日队列")
    }

    func testStudyStartTodayRespectsPendingReviewAndCheckedSpellingProtection() async throws {
        // 保护场景 1：有提交失败的待确认闪卡评分时，startToday 不得重置或切换范围。
        let reviewServer = try StudyMockServer(ids: ["101", "102"])
        reviewServer.reviewResponses = [MockHTTPResponse(statusCode: 503)]
        let reviewHarness = try NetworkTestHarness(handler: reviewServer.handle)
        let reviewStudy = StudyModel(service: studyTestService(reviewHarness))
        reviewStudy.open(scope: .due)
        await reviewStudy.loadIfNeeded()
        reviewStudy.flip()
        await reviewStudy.rate(.hard)
        XCTAssertTrue(reviewStudy.hasPendingReview)

        reviewStudy.startToday()
        XCTAssertEqual(reviewStudy.scope, .due, "存在待确认评分时不能切走范围")
        XCTAssertTrue(reviewStudy.hasPendingReview)
        XCTAssertEqual(reviewStudy.currentCard?.wordId, "201")

        // 保护场景 2：拼写已经判分、等待用户确认评级时，startToday 不得切回闪卡丢弃成绩。
        let spellingServer = try StudyMockServer(ids: ["101", "102"])
        let spellingHarness = try NetworkTestHarness(handler: spellingServer.handle)
        let spellingStudy = StudyModel(service: studyTestService(spellingHarness))
        await spellingStudy.loadIfNeeded()
        await spellingStudy.navigate(.next)
        spellingStudy.changeMode(.spelling)
        spellingStudy.updateAnswer("word-102")
        await spellingStudy.checkSpelling()
        XCTAssertTrue(spellingStudy.canSubmitSpelling)

        spellingStudy.startToday()
        XCTAssertEqual(spellingStudy.mode, .spelling, "已核对的拼写结果不能被首页按钮切回闪卡覆盖")
        XCTAssertEqual(spellingStudy.currentCard?.wordId, "102")
        XCTAssertEqual(spellingStudy.firstAnswer, "word-102")
    }

    func testChatListModelDidOpenConversationIgnoresDeletedIDsAndClearsOnDelete() async throws {
        let deletedID = chatTestConversationId
        let activeID = "2ce88430-aa0e-4d55-cfd7-c343001dc35e"
        let harness = try NetworkTestHarness { request in
            if request.httpMethod == "DELETE" {
                XCTAssertEqual(request.url?.path, "/api/v1/ai/conversations/\(deletedID)")
                return MockHTTPResponse(statusCode: 204)
            }
            return try chatJSON([chatSummaryFixture(id: deletedID), chatSummaryFixture(id: activeID)])
        }
        let model = ChatListModel(service: chatTestService(harness))
        await model.refreshConversations()

        // 初始未打开任何对话时，不替用户默认选中第一条。
        XCTAssertNil(model.currentConversationID)

        // 打开会话后记录当前 ID；成功删除该会话后必须清空当前 ID。
        model.didOpenConversation(deletedID)
        XCTAssertEqual(model.currentConversationID, deletedID)
        await model.deleteConversation(id: deletedID)
        XCTAssertNil(model.currentConversationID, "删除当前正在记录的会话后必须清零，防止练习中心重新打开已删除会话")

        // 如果晚到的界面回调再次上报已删除 ID，必须直接忽略。
        model.didOpenConversation(deletedID)
        XCTAssertNil(model.currentConversationID, "已删除的会话 ID 不能被 didOpenConversation 重新写入")

        // 打开另一条未删除会话仍正常工作。
        model.didOpenConversation(activeID)
        XCTAssertEqual(model.currentConversationID, activeID)
    }

    func testHomeNavigationStatePushDeduplicatesAndUpdatesHighlight() {
        var recordedBreadcrumbs: [String] = []
        let state = HomeNavigationState { recordedBreadcrumbs.append($0) }

        let entries: [(HomePage, AppTab, String)] = [
            (.reader(id: "lesson-1", course: "course-1", title: "课文一", blind: false), .lessons, "push:reader"),
            (.reader(id: "lesson-1", course: "course-1", title: "课文一", blind: true), .lessons, "push:listening"),
            (.speaking, .chat, "push:speaking"),
            (.grammar, .home, "push:grammar")
        ]

        for (page, expectedTab, expectedBreadcrumb) in entries {
            let initialStackID = state.stackID
            // 每次从干净根栈推入单个快捷练习入口。
            let pushed = state.push(page)
            XCTAssertTrue(pushed, "首次推入 \(page) 应成功")
            XCTAssertEqual(state.path.count, 1)
            XCTAssertEqual(state.pushedPages, [page])
            XCTAssertEqual(state.highlightedTab, expectedTab)
            XCTAssertEqual(state.stackID, initialStackID, "普通 push 不应重建 NavigationStack")
            XCTAssertEqual(recordedBreadcrumbs.last, expectedBreadcrumb)

            // 快速双击同一入口必须被去重拦截，避免重复推入两层相同页面。
            let duplicated = state.push(page)
            XCTAssertFalse(duplicated, "连续重复推入相同页面 \(page) 必须被拦截")
            XCTAssertEqual(state.path.count, 1)
            XCTAssertEqual(state.pushedPages, [page])

            // 重置回首页根页应清空路径、复位高亮并更换 stackID 以彻底重建底层 UINavigationController。
            state.resetToRoot()
            XCTAssertTrue(state.path.isEmpty)
            XCTAssertTrue(state.pushedPages.isEmpty)
            XCTAssertEqual(state.highlightedTab, .home)
            XCTAssertNotEqual(state.stackID, initialStackID, "非空栈重置必须生成新的 stackID")
            XCTAssertEqual(recordedBreadcrumbs.last, "reset:home")
        }

        // 面包屑只记录静态路由名，绝不含课文 ID、课程 ID 或标题等业务内容。
        XCTAssertFalse(recordedBreadcrumbs.joined(separator: "\n").contains("lesson-1"))
        XCTAssertFalse(recordedBreadcrumbs.joined(separator: "\n").contains("course-1"))
        XCTAssertFalse(recordedBreadcrumbs.joined(separator: "\n").contains("课文一"))
    }

    func testHomeNavigationStateResetToRootIsIdempotentWhenAlreadyAtRoot() {
        var recordedBreadcrumbs: [String] = []
        let state = HomeNavigationState { recordedBreadcrumbs.append($0) }
        let initialStackID = state.stackID

        // 已在首页根页且高亮为 .home 时，重复点击底部“首页”Tab 不得更换 stackID 或触发多余重建。
        state.resetToRoot()
        XCTAssertEqual(state.stackID, initialStackID)
        XCTAssertTrue(state.path.isEmpty)
        XCTAssertTrue(state.pushedPages.isEmpty)
        XCTAssertEqual(state.highlightedTab, .home)
        XCTAssertTrue(recordedBreadcrumbs.isEmpty, "幂等空重置不应产生多余面包屑或重建")
    }

    func testHomeNavigationStateSyncPathCountTrimsMirrorStackAndRestoresHighlight() {
        let state = HomeNavigationState { _ in }
        let initialStackID = state.stackID

        // 模拟两级跳转：首页 -> 练习中心(.home) -> 口语(.chat)
        XCTAssertTrue(state.push(.practice))
        XCTAssertTrue(state.push(.speaking))
        XCTAssertEqual(state.path.count, 2)
        XCTAssertEqual(state.pushedPages, [.practice, .speaking])
        XCTAssertEqual(state.highlightedTab, .chat)

        // 模拟系统右滑返回一层（从口语回到练习中心）：镜像栈应裁成 1 层，底栏高亮恢复 .home。
        state.path.removeLast()
        state.syncPathCount(state.path.count)
        XCTAssertEqual(state.pushedPages, [.practice])
        XCTAssertEqual(state.highlightedTab, .home)
        XCTAssertEqual(state.stackID, initialStackID, "系统返回手势不应重建 stackID")

        // 继续推入语法再全部退回首页根页。
        XCTAssertTrue(state.push(.grammar))
        XCTAssertEqual(state.pushedPages, [.practice, .grammar])
        state.path.removeLast(state.path.count)
        state.syncPathCount(0)
        XCTAssertTrue(state.pushedPages.isEmpty)
        XCTAssertEqual(state.highlightedTab, .home)
    }

    func testHomeNavigationStateBlocksReentryPushUntilRebuiltStackMounts() {
        let state = HomeNavigationState { _ in }
        state.markStackMounted(state.stackID)
        XCTAssertTrue(state.isReadyForNavigation)

        // 推入页面后触发 resetToRoot：stackID 更新，但在新栈触发 onAppear 前必须拦截重入 push。
        XCTAssertTrue(state.push(.speaking))
        state.resetToRoot()
        XCTAssertFalse(state.isReadyForNavigation, "新 NavigationStack 尚未完成挂载前必须阻止重入 push")
        XCTAssertFalse(state.push(.grammar))
        XCTAssertTrue(state.path.isEmpty)

        // 新栈完成挂载后恢复可推入状态。
        state.markStackMounted(state.stackID)
        XCTAssertTrue(state.isReadyForNavigation)
        XCTAssertTrue(state.push(.grammar))
        XCTAssertEqual(state.pushedPages, [.grammar])
    }

    func testStaleStackOnAppearCallbacksCannotOverwriteHomeHighlightOrMountNewStack() {
        let state = HomeNavigationState { _ in }
        let oldStackID = state.stackID
        state.handleRootAppear(for: oldStackID)
        XCTAssertTrue(state.isReadyForNavigation)

        // 先推入口语页（底栏高亮切到 .chat），再立即点击首页 Tab 重置回根页（生成全新 stackID）。
        XCTAssertTrue(state.push(.speaking))
        XCTAssertEqual(state.highlightedTab, .chat)
        state.resetToRoot()
        let newStackID = state.stackID
        XCTAssertNotEqual(newStackID, oldStackID)
        XCTAssertEqual(state.highlightedTab, .home)
        XCTAssertFalse(state.isReadyForNavigation, "新栈尚未完成挂载前必须保持拦截状态")

        // 模拟已被替换卸载的旧栈延迟触发各种 onAppear 回调：
        // 1. 旧栈口语/阅读子页的 onAppear 不得把首页 .home 高亮覆写回 .chat / .lessons；
        // 2. 旧栈二级 AppRoute 的 onAppear 不得把首页 .home 高亮覆写回 .study；
        // 3. 旧栈根页的 onAppear 不得误把新栈标为已挂载。
        state.handleDestinationAppear(.speaking, for: oldStackID)
        state.handleDestinationAppear(.reader(id: "20", course: "7", title: "测试课程", blind: false), for: oldStackID)
        state.handleAppRouteAppear(.notebook, for: oldStackID)
        state.handleRootAppear(for: oldStackID)

        XCTAssertEqual(state.highlightedTab, .home, "废弃旧栈延迟触发的 onAppear 不得覆写首页 .home 高亮")
        XCTAssertEqual(state.mountedStackID, oldStackID, "旧栈回调不得把新 stackID 提前标为已挂载")
        XCTAssertFalse(state.isReadyForNavigation)

        // 只有新栈根页真正挂载后，才恢复可推入状态且高亮保持 .home。
        state.handleRootAppear(for: newStackID)
        XCTAssertEqual(state.mountedStackID, newStackID)
        XCTAssertTrue(state.isReadyForNavigation)
        XCTAssertEqual(state.highlightedTab, .home)
    }

    func testRootAppearWithPrefilledSubpageMarksStackMountedWithoutResettingSubpageHighlight() {
        // 模拟带预推入子页（如调试截图或深链落页）启动首页栈：初始底栏高亮应为 .chat。
        let state = HomeNavigationState(initialPages: [.speaking])
        XCTAssertEqual(state.highlightedTab, .chat)

        // 根页触发 onAppear 时应登记当前 stackID 已挂载，但因栈顶仍在 .speaking，不得把高亮误改回 .home。
        state.handleRootAppear(for: state.stackID)
        XCTAssertEqual(state.mountedStackID, state.stackID)
        XCTAssertTrue(state.isReadyForNavigation)
        XCTAssertEqual(state.highlightedTab, .chat)
    }
}

import Foundation
import XCTest
@testable import EnglishLearning

/// 直接测试界面使用的手势规则；这些测试不依赖模拟器触摸坐标或动画帧数。
final class StudyGestureTests: XCTestCase {
    func testDragFollowsFingerAndUsesActualReleaseThresholdInBothDirections() {
        var drag = StudyCardGesture()
        drag.update(x: -60, y: 5, canGoPrevious: true, canGoNext: true)
        XCTAssertEqual(drag.offset, -60, "拖动中应跟随手指，而不是只在松手后跳转")
        XCTAssertNil(drag.destination(x: -65.9, y: 5, width: 300, canGoPrevious: true, canGoNext: true))
        XCTAssertEqual(drag.destination(x: -66, y: 5, width: 300, canGoPrevious: true, canGoNext: true), .next)
        XCTAssertEqual(drag.destination(x: 66, y: 5, width: 300, canGoPrevious: true, canGoNext: true), .previous)
        // 即使曾经拖得很远，只要松手前退回阈值内，就必须回弹而不切词。
        drag.update(x: -180, y: 0, canGoPrevious: true, canGoNext: true)
        XCTAssertNil(drag.destination(x: -20, y: 0, width: 300, canGoPrevious: true, canGoNext: true))
    }

    func testShortTapDoesNotStartDragAndSmallCardsKeepMinimumThreshold() {
        var drag = StudyCardGesture()
        drag.update(x: 8, y: 2, canGoPrevious: true, canGoNext: true)
        XCTAssertNil(drag.isHorizontal)
        XCTAssertEqual(drag.offset, 0)
        XCTAssertNil(drag.destination(x: 8, y: 2, width: 100, canGoPrevious: true, canGoNext: true))
        drag.update(x: 16, y: 0, canGoPrevious: true, canGoNext: true)
        XCTAssertNil(drag.destination(x: 43.9, y: 0, width: 100, canGoPrevious: true, canGoNext: true))
        XCTAssertEqual(drag.destination(x: 44, y: 0, width: 100, canGoPrevious: true, canGoNext: true), .previous)
        XCTAssertNil(drag.destination(x: 100, y: 0, width: 0, canGoPrevious: true, canGoNext: true))
    }

    func testVerticalScrollLocksDirectionEvenWhenFingerLaterMovesSideways() {
        var drag = StudyCardGesture()
        drag.update(x: 5, y: 30, canGoPrevious: true, canGoNext: true)
        drag.update(x: 160, y: 40, canGoPrevious: true, canGoNext: true)
        XCTAssertEqual(drag.isHorizontal, false)
        XCTAssertEqual(drag.offset, 0)
        XCTAssertNil(drag.destination(x: 160, y: 40, width: 300, canGoPrevious: true, canGoNext: true))
    }

    func testDragStartedWhileLoadingCannotBecomeNavigationWhenLoadingFinishes() {
        // 同一触摸跨越网络加载结束时刻；横向、竖向起拖都不能在中途取得切词资格。
        for initial in [(x: 5.0, y: 30.0), (x: -30.0, y: 5.0)] {
            var drag = StudyCardGesture()
            drag.update(x: initial.x, y: initial.y, canGoPrevious: false, canGoNext: false,
                        canNavigate: false)
            drag.update(x: -160, y: 40, canGoPrevious: true, canGoNext: true, canNavigate: true)
            XCTAssertEqual(drag.startedEnabled, false)
            XCTAssertEqual(drag.offset, 0)
            XCTAssertNil(drag.destination(x: -160, y: 40, width: 300,
                                          canGoPrevious: true, canGoNext: true))
        }
        // 松手后 GestureState 会重新创建默认状态，下一次正常横滑应恢复可用。
        var freshDrag = StudyCardGesture()
        freshDrag.update(x: -160, y: 40, canGoPrevious: true, canGoNext: true, canNavigate: true)
        XCTAssertEqual(freshDrag.destination(x: -160, y: 40, width: 300,
                                             canGoPrevious: true, canGoNext: true), .next)
    }

    func testDiagonalOrUnavailableDirectionReturnsToRest() {
        var diagonal = StudyCardGesture()
        diagonal.update(x: 100, y: 100, canGoPrevious: true, canGoNext: true)
        XCTAssertEqual(diagonal.offset, 0)
        XCTAssertNil(diagonal.destination(x: 100, y: 100, width: 300, canGoPrevious: true, canGoNext: true))
        var edge = StudyCardGesture()
        edge.update(x: 100, y: 0, canGoPrevious: false, canGoNext: true)
        XCTAssertEqual(edge.offset, 20, "边界提供阻尼反馈，但不允许越界")
        XCTAssertNil(edge.destination(x: 100, y: 0, width: 300, canGoPrevious: false, canGoNext: true))
        edge.update(x: -100, y: 0, canGoPrevious: true, canGoNext: false)
        XCTAssertEqual(edge.offset, -20)
        XCTAssertNil(edge.destination(x: -100, y: 0, width: 300, canGoPrevious: true, canGoNext: false))
        // 即使起拖时允许下一词，提交锁在松手前变化也必须阻止切换。
        XCTAssertNil(edge.destination(x: -100, y: 0, width: 300, canGoPrevious: false, canGoNext: false))
        XCTAssertNil(edge.destination(x: 100, y: 100, width: 300, canGoPrevious: true, canGoNext: true))
    }

    /// 回归测试：覆盖完整的 `update(...) -> end(...)` 生命周期，
    /// 验证左滑超阈值返回 `.next`、右滑超阈值返回 `.previous`，且 `end(...)` 之后状态机自动归零。
    func testEndResolvesSwipeDirectionAndResetsStateMachine() {
        var leftSwipe = StudyCardGesture()
        leftSwipe.update(x: -80, y: 4, canGoPrevious: true, canGoNext: true)
        XCTAssertEqual(leftSwipe.isHorizontal, true)
        XCTAssertEqual(leftSwipe.offset, -80)
        let leftDirection = leftSwipe.end(
            x: -80, y: 4, width: 300,
            canGoPrevious: true, canGoNext: true, canNavigate: true
        )
        XCTAssertEqual(leftDirection, .next, "左滑超过阈值松手应切换到下一词")
        XCTAssertEqual(leftSwipe, StudyCardGesture(), "结算后手势状态机必须立刻归零，不能残留偏移或方向锁")

        var rightSwipe = StudyCardGesture()
        rightSwipe.update(x: 90, y: -6, canGoPrevious: true, canGoNext: true)
        let rightDirection = rightSwipe.end(
            x: 90, y: -6, width: 300,
            canGoPrevious: true, canGoNext: true, canNavigate: true
        )
        XCTAssertEqual(rightDirection, .previous, "右滑超过阈值松手应切换到上一词")
        XCTAssertEqual(rightSwipe, StudyCardGesture())
    }

    /// 回归测试：极速轻扫可能跳过中间 `.onChanged` 直接进入 `.onEnded`，
    /// 验证 `end(...)` 会自动兜底完成方向与资格锁定并正确返回目标方向，同时仍拒判斜滑与无权限场景。
    func testFastFlickDirectlyCallingEndStillNavigatesAndRespectsGuards() {
        var fastLeft = StudyCardGesture()
        XCTAssertEqual(
            fastLeft.end(x: -100, y: 8, width: 320, canGoPrevious: true, canGoNext: true, canNavigate: true),
            .next
        )
        XCTAssertEqual(fastLeft, StudyCardGesture())

        var fastRight = StudyCardGesture()
        XCTAssertEqual(
            fastRight.end(x: 100, y: 5, width: 320, canGoPrevious: true, canGoNext: true, canNavigate: true),
            .previous
        )
        XCTAssertEqual(fastRight, StudyCardGesture())

        // 极速轻扫若处于禁用切词（如加载/提交中或拼写输入框聚焦）仍不得误导航。
        var locked = StudyCardGesture()
        XCTAssertNil(
            locked.end(x: -120, y: 0, width: 320, canGoPrevious: true, canGoNext: true, canNavigate: false)
        )
        XCTAssertEqual(locked, StudyCardGesture())

        // 起拖时允许切词，但松手瞬间切词被锁住（如提交刚发起），end 必须拒判并复位。
        var lockedAtRelease = StudyCardGesture()
        lockedAtRelease.update(x: -90, y: 0, canGoPrevious: true, canGoNext: true, canNavigate: true)
        XCTAssertNil(
            lockedAtRelease.end(x: -90, y: 0, width: 320, canGoPrevious: true, canGoNext: true, canNavigate: false)
        )
        XCTAssertEqual(lockedAtRelease, StudyCardGesture())
    }

    /// 回归测试：手势被系统取消（来电、边缘返回或内层 ScrollView 抢占）而未走 `.onEnded` 时，
    /// 调用 `cancel()` 应彻底清零偏移量与方向锁，保证不会卡在半偏移状态也不误触发导航。
    func testSystemCancellationClearsOffsetAndLocksWithoutNavigating() {
        var interrupted = StudyCardGesture()
        interrupted.update(x: -95, y: 3, canGoPrevious: true, canGoNext: true, canNavigate: true)
        XCTAssertEqual(interrupted.offset, -95)
        XCTAssertEqual(interrupted.isHorizontal, true)
        XCTAssertEqual(interrupted.startedEnabled, true)

        interrupted.cancel()
        XCTAssertEqual(interrupted.offset, 0)
        XCTAssertNil(interrupted.isHorizontal)
        XCTAssertNil(interrupted.startedEnabled)
        XCTAssertEqual(interrupted, StudyCardGesture())
        XCTAssertNil(
            interrupted.destination(x: -95, y: 3, width: 300, canGoPrevious: true, canGoNext: true),
            "取消复位后不得凭旧位移误导航"
        )
    }
}

/// 经现有网络测试链路验证切词不会计分、评分不会删错卡，以及沉浸状态不会被换词清除。
@MainActor
final class StudyNavigationTests: XCTestCase {
    func testBrowsingBothDirectionsPreservesQueueAndDoesNotSubmitReviews() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        XCTAssertFalse(model.canGoPrevious)
        XCTAssertTrue(model.canGoNext)
        model.flip()
        await model.navigate(.next)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.word?.id, "102")
        XCTAssertEqual(model.preview?.wordId, "102")
        XCTAssertFalse(model.isFlipped)
        XCTAssertFalse(model.canRate)
        XCTAssertTrue(model.canGoPrevious)
        await model.navigate(.next)
        XCTAssertFalse(model.canGoNext)
        await model.navigate(.next)
        XCTAssertEqual(model.currentCard?.wordId, "103", "最后一张不循环，也不丢掉前面未评分的词")
        await model.navigate(.previous)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.navigationDirection, .previous)
        await model.navigate(.previous)
        await model.navigate(.previous)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(model.cards.map(\.wordId), ["101", "102", "103"])
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertEqual(model.totalCount, 3)
        XCTAssertFalse(harness.requests.contains { $0.httpMethod == "POST" })
    }

    func testSwipeReleaseNavigatesBothDirectionsWithoutSubmittingOrFlipping() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        // 将生产手势规则的松手结果交给生产模型，覆盖左滑下一词、右滑上一词的完整业务链。
        // UIKit 真正派发触摸仍在 PR 的真机步骤中确认，不能把这个测试称为真机滑动验证。
        for (translation, expected) in [(-120.0, "102"), (120.0, "101")] {
            var gesture = StudyCardGesture()
            gesture.update(x: translation, y: 5, canGoPrevious: model.canGoPrevious,
                           canGoNext: model.canGoNext, canNavigate: model.canNavigate)
            let direction = try XCTUnwrap(gesture.end(
                x: translation, y: 5, width: 343,
                canGoPrevious: model.canGoPrevious, canGoNext: model.canGoNext,
                canNavigate: model.canNavigate
            ))
            XCTAssertEqual(gesture, StudyCardGesture(), "每次松手结算后手势状态应自动归零")
            await model.navigate(direction)
            XCTAssertEqual(model.currentCard?.id, expected)
            XCTAssertFalse(model.isFlipped)
            XCTAssertEqual(model.cards.count, 3)
            XCTAssertEqual(model.completedCount, 0)
        }
        XCTAssertFalse(harness.requests.contains { $0.httpMethod == "POST" })
    }

    func testRatingBrowsedCardRemovesThatWordAndKeepsSkippedWords() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        await model.navigate(.next)
        model.flip()
        await model.rate(.good)
        XCTAssertEqual(model.lastCompletedCard?.word.id, "102")
        XCTAssertEqual(model.cards.map(\.wordId), ["101", "103"])
        XCTAssertEqual(model.currentCard?.wordId, "103")
        XCTAssertEqual(model.completedCount, 1)
        XCTAssertEqual(model.totalCount, 3)
        // 在队尾评分后回到仍未评分的词，不能误报整轮完成。
        model.flip()
        await model.rate(.easy)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertFalse(model.isComplete)
        XCTAssertTrue(model.canGoPrevious, "队列开头仍可回看最近已保存的词")
        let count = harness.requests.count
        await model.navigate(.previous)
        XCTAssertEqual(harness.requests.count, count, "回看由只读弹层承接，不再次入队或计分")
        model.flip()
        await model.rate(.hard)
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(model.completedCount, 3)
        XCTAssertEqual(server.reviewBodies.count, 3)
    }

    func testRefreshPreservesSelectedWordAndNewScopeResetsPosition() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        // 第二次刷新移除前一项；不能仅保留旧索引，否则会跳到另一个词。
        server.pages = [try StudyMockServer.queue(["101", "102", "103"]),
                        try StudyMockServer.queue(["102", "103"])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        await model.navigate(.next)
        model.flip()
        await model.load(scope: .all)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.currentIndex, 0)
        XCTAssertTrue(model.isFlipped, "仍是同一词的刷新应保留翻面状态")
        await model.navigate(.next)
        await model.load(scope: .due)
        XCTAssertEqual(model.currentIndex, 0)
        XCTAssertEqual(model.currentCard?.wordId, "201")
        XCTAssertFalse(model.isFlipped)
    }

    func testPendingReviewBlocksNavigationAndRetryStillUsesSelectedWord() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        server.reviewResponses = [MockHTTPResponse(statusCode: 503)]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        await model.navigate(.next)
        model.flip()
        await model.rate(.hard)
        XCTAssertTrue(model.hasPendingReview)
        XCTAssertFalse(model.canGoNext)
        XCTAssertFalse(model.canGoPrevious)
        let count = harness.requests.count
        await model.navigate(.next)
        await model.navigate(.previous)
        XCTAssertEqual(harness.requests.count, count)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        await model.retryReview()
        XCTAssertEqual(model.lastCompletedCard?.word.id, "102")
        XCTAssertEqual(model.cards.map(\.wordId), ["101", "103"])
        let posts = harness.requests.filter { $0.httpMethod == "POST" }
        XCTAssertEqual(posts[0].value(forHTTPHeaderField: "Idempotency-Key"),
                       posts[1].value(forHTTPHeaderField: "Idempotency-Key"))
    }

    func testNavigationIsLockedWhileReviewIsInFlight() async throws {
        let started = expectation(description: "评分正在进行")
        let server = try StudyMockServer()
        server.reviewResponses = [MockHTTPResponse(keepsConnectionOpen: true)]
        server.onReview = { started.fulfill() }
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        let task = Task { await model.rate(.good) }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertFalse(model.canNavigate)
        let count = harness.requests.count
        await model.navigate(.next)
        XCTAssertEqual(model.currentCard?.wordId, "101")
        XCTAssertEqual(harness.requests.count, count)
        task.cancel()
        await task.value
    }

    func testSpellingDraftCanBrowseButFrozenAnswerAndExpiredSessionCannot() async throws {
        let server = try StudyMockServer()
        let harness = try NetworkTestHarness(handler: server.handle)
        let context = SessionContext()
        let model = StudyModel(service: studyTestService(harness, context: context), sessionContext: context)
        await model.loadIfNeeded()
        model.changeMode(.spelling)
        model.updateAnswer("first attempt")
        XCTAssertTrue(model.canNavigate)
        await model.navigate(.next)
        // 草稿只在明确切词时清空；浏览仍不产生评分，也不从队列移除跳过的卡片。
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.answer, "")
        XCTAssertEqual(model.cards.map(\.wordId), ["101", "102"])
        XCTAssertEqual(model.completedCount, 0)
        XCTAssertTrue(server.spellingBodies.isEmpty)
        model.updateAnswer("wrong")
        await model.checkSpelling()
        XCTAssertFalse(model.canNavigate, "首次答案已经判定时必须先确认成绩，不能通过切词绕开提交")
        await model.navigate(.previous)
        XCTAssertEqual(model.currentCard?.wordId, "102")
        XCTAssertEqual(model.firstAnswer, "wrong")
        context.advance()
        let count = harness.requests.count
        await model.navigate(.previous)
        XCTAssertEqual(harness.requests.count, count)
        XCTAssertEqual(model.currentCard?.wordId, "102")
    }

    func testImmersionShowsAnswerBlocksFlipAndPersistsAcrossNavigationAndRating() async throws {
        let server = try StudyMockServer(ids: ["101", "102", "103"])
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.flip()
        XCTAssertTrue(model.isFlipped)
        model.setImmersive(false)
        XCTAssertTrue(model.isFlipped, "重复点选学习胶囊不能重置已翻开的卡片")
        model.setImmersive(true)
        XCTAssertTrue(model.isImmersive)
        XCTAssertFalse(model.isFlipped)
        model.flip()
        // 新口径用 showsAnswer 决定可见内容，isFlipped 只表示学习模式的手动翻面。
        XCTAssertFalse(model.isFlipped, "沉浸不切换到隐藏答案的正面")
        XCTAssertTrue(model.showsAnswer, "进入沉浸立即展示释义，与 Web 一致")
        XCTAssertTrue(model.canRate, "沉浸可直接自评")
        await model.navigate(.next)
        XCTAssertTrue(model.isImmersive)
        XCTAssertTrue(model.showsAnswer, "新卡也直接展示释义")
        XCTAssertFalse(model.isFlipped)
        await model.rate(.good)
        XCTAssertTrue(model.isImmersive)
        XCTAssertFalse(model.isFlipped)
        XCTAssertEqual(model.currentCard?.wordId, "103")
        model.setImmersive(false)
        XCTAssertFalse(model.isFlipped, "退出沉浸后仍从单词面开始")
        XCTAssertFalse(model.showsAnswer)
        XCTAssertTrue(model.showsRatings, "翻面前仍保留四档位置，只禁用提交，防止布局跳动")
        XCTAssertFalse(model.canRate)
        model.flip()
        XCTAssertTrue(model.isFlipped)
        XCTAssertTrue(model.canRate)
    }

    func testImmersionSurvivesRefreshAndModeChangeButNeverEnablesSpellingRating() async throws {
        let server = try StudyMockServer()
        server.pages = [try StudyMockServer.queue(["101", "102"])]
        let harness = try NetworkTestHarness(handler: server.handle)
        let model = StudyModel(service: studyTestService(harness))
        await model.loadIfNeeded()
        model.setImmersive(true)
        await model.load(scope: .all)
        XCTAssertTrue(model.isImmersive)
        model.changeMode(.spelling)
        XCTAssertFalse(model.showsRatings)
        XCTAssertFalse(model.showsAnswer, "拼写不能因闪卡沉浸偏好而提前显示答案")
        XCTAssertFalse(model.canRate)
        model.setImmersive(false)
        XCTAssertTrue(model.isImmersive, "拼写流程不能改写闪卡的沉浸偏好")
        model.changeMode(.flashcard)
        XCTAssertTrue(model.isImmersive)
        XCTAssertFalse(model.isFlipped)
        let freshModel = StudyModel(service: studyTestService(harness))
        XCTAssertFalse(freshModel.isImmersive, "新学习模型不从磁盘或全局设置恢复本页偏好")
    }
}

import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 首页快捷练习导航状态机回归测试：
/// 用完全确定性的状态机转移替代对模拟器 `UIWindow` 挂载、异步 `.task` 与网络请求计数的轮询等待，
/// 彻底消除 CI 模拟器调度抖动造成的偶发超时，同时精准守住真机闪退修复的全部核心不变量：
/// 1. 多轮 `push -> 底部首页 Tab 重置(resetToRoot) -> 新栈挂载(handleRootAppear) -> 再 push` 闭环无状态撕裂；
/// 2. 重置后、新 `NavigationStack` 尚未完成挂载前，严格拦截一切重入 `push`；
/// 3. 被替换的旧栈若在卸载过渡期延迟触发根页 / `HomePage` / 二级 `AppRoute` 的 `onAppear`，不得覆写首页 `.home` 高亮或提前将新栈标为就绪；
/// 4. 跨 Tab 跳转（`showAllCourses` / 切去聊天 Tab）后的幂等重置、系统手势返回 `syncPathCount` 与脱敏面包屑均保持一致；
/// 5. 保留一条最小化 `RootTabView` 装配冒烟，确认生产宿主视图与 `HomeNavigationState` 接线无回归。
@MainActor
final class HomeQuickEntryNavigationTests: XCTestCase {
    /// 覆盖真机多轮复现路径：
    /// 首页快捷练习四入口（口语连续两次、语法、阅读、听力盲听）循环执行 5 轮，
    /// 每一轮完整校验：正常推入 -> 双击去重 -> 活跃栈 onAppear -> 非栈顶回调拦截 ->
    /// 点底栏“首页”重置 -> 幂等二次重置 -> 挂载前防重入 -> 旧栈延迟 onAppear 拦截 -> 新栈挂载恢复。
    func testRepeatedQuickEntryPushResetAndReentryPreservesStateMachineInvariants() {
        var breadcrumbs: [String] = []
        let state = HomeNavigationState { breadcrumbs.append($0) }

        // 模拟 HomeView 首次挂载到真实界面：根页 onAppear 带着初始 stackID 上报挂载完成。
        let initialStackID = state.stackID
        state.handleRootAppear(for: initialStackID)
        XCTAssertEqual(state.mountedStackID, initialStackID)
        XCTAssertTrue(state.isReadyForNavigation)
        XCTAssertEqual(state.highlightedTab, .home)

        let readerPage = HomePage.reader(id: "20", course: "7", title: "测试课程", blind: false)
        let listeningPage = HomePage.reader(id: "20", course: "7", title: "测试课程", blind: true)

        // 按真机闪退复现顺序编排单轮动作序列：
        // 口语两次（覆盖“同一入口退出后立刻二次进入”）-> 语法 -> 阅读 -> 听力（盲听）。
        let cycleEntries: [(page: HomePage, expectedTab: AppTab, expectedBreadcrumb: String, unrelatedPage: HomePage)] = [
            (.speaking, .chat, "push:speaking", .grammar),
            (.speaking, .chat, "push:speaking", readerPage),
            (.grammar, .home, "push:grammar", .speaking),
            (readerPage, .lessons, "push:reader", .speaking),
            (listeningPage, .lessons, "push:listening", .speaking)
        ]

        // 连续执行 5 轮，确保跨多代 stackID 迭代后状态机始终干净稳定。
        for round in 1...5 {
            for (stepIndex, entry) in cycleEntries.enumerated() {
                let stepLabel = "第 \(round) 轮第 \(stepIndex + 1) 步(\(entry.expectedBreadcrumb))"
                let stackBeforePush = state.stackID

                // 1. 推入目标快捷练习入口：路径、镜像栈、底栏高亮与静态脱敏面包屑必须同步更新，且不更换 stackID。
                XCTAssertTrue(state.canPush(entry.page), "\(stepLabel)：新栈已就绪，应允许推入")
                XCTAssertTrue(state.push(entry.page), "\(stepLabel)：首次 push 应成功")
                XCTAssertEqual(state.path.count, 1, "\(stepLabel)：NavigationPath 层数应为 1")
                XCTAssertEqual(state.pushedPages, [entry.page], "\(stepLabel)：镜像栈应与当前页面一致")
                XCTAssertEqual(state.highlightedTab, entry.expectedTab, "\(stepLabel)：底栏高亮应匹配目标页归属")
                XCTAssertEqual(state.stackID, stackBeforePush, "\(stepLabel)：普通 push 不应触发 NavigationStack 重建")
                XCTAssertEqual(breadcrumbs.last, entry.expectedBreadcrumb, "\(stepLabel)：应记录静态脱敏面包屑")

                // 2. 双击去重保护：连续重复推入同一页面必须被拦截，不能叠加重复页面或写入多余面包屑。
                let countBeforeDuplicate = breadcrumbs.count
                XCTAssertFalse(state.canPush(entry.page), "\(stepLabel)：栈顶已是同一页面时 canPush 应为 false")
                XCTAssertFalse(state.push(entry.page), "\(stepLabel)：重复双击同一入口必须被拦截")
                XCTAssertEqual(state.path.count, 1)
                XCTAssertEqual(state.pushedPages, [entry.page])
                XCTAssertEqual(breadcrumbs.count, countBeforeDuplicate)

                // 3. 活跃栈目的页 onAppear 应维持目标页高亮；非栈顶页面即使携带相同 stackID 也不得抢改高亮。
                state.handleDestinationAppear(entry.page, for: stackBeforePush)
                XCTAssertEqual(state.highlightedTab, entry.expectedTab)
                state.handleDestinationAppear(entry.unrelatedPage, for: stackBeforePush)
                XCTAssertEqual(state.highlightedTab, entry.expectedTab, "\(stepLabel)：非栈顶页面回调不得覆盖当前高亮")

                // 4. 模拟用户点击底部“首页”Tab（RootTabView.selectTab(.home) 调用 homeNavigation.resetToRoot()）：
                //    必须清空导航路径与镜像栈、把底栏高亮复位回 .home，并生成全新 stackID 替换旧栈。
                state.resetToRoot()
                let rebuiltStackID = state.stackID
                XCTAssertTrue(state.path.isEmpty, "\(stepLabel)：重置后 NavigationPath 必须清空")
                XCTAssertTrue(state.pushedPages.isEmpty, "\(stepLabel)：重置后镜像栈必须清空")
                XCTAssertEqual(state.highlightedTab, .home, "\(stepLabel)：重置后底栏高亮必须复位为 .home")
                XCTAssertNotEqual(rebuiltStackID, stackBeforePush, "\(stepLabel)：非空栈重置必须切换 stackID 重建底层栈")
                XCTAssertEqual(state.mountedStackID, stackBeforePush, "\(stepLabel)：新栈尚未挂载前 mountedStackID 仍为旧栈 ID")
                XCTAssertEqual(breadcrumbs.last, "reset:home")

                // 5. 在已回到根页的状态下再次点击底部“首页”Tab：必须完全幂等，不再次更换 stackID，也不多记面包屑。
                let countAfterReset = breadcrumbs.count
                state.resetToRoot()
                XCTAssertEqual(state.stackID, rebuiltStackID, "\(stepLabel)：空根栈重复 resetToRoot 必须幂等")
                XCTAssertEqual(breadcrumbs.count, countAfterReset)

                // 6. 防重入拦截：新 NavigationStack 尚未触发根页 handleRootAppear 前，
                //    任何快捷练习入口的 push 都必须被拦下，防止重建与二次推入在同一帧发生竞争。
                XCTAssertFalse(state.isReadyForNavigation, "\(stepLabel)：新栈未挂载前必须处于未就绪状态")
                for blockedPage in [entry.page, .speaking, .grammar, readerPage, listeningPage] {
                    XCTAssertFalse(state.canPush(blockedPage), "\(stepLabel)：未就绪时 canPush 必须返回 false")
                    XCTAssertFalse(state.push(blockedPage), "\(stepLabel)：未就绪时 push 必须被防重入拦截")
                }
                XCTAssertTrue(state.path.isEmpty)
                XCTAssertTrue(state.pushedPages.isEmpty)
                XCTAssertEqual(breadcrumbs.count, countAfterReset, "\(stepLabel)：被防重入拦截的 push 不得记录面包屑")

                // 7. 旧栈延迟 onAppear 拦截：
                //    模拟被替换卸载的旧栈延迟上报目的页、二级 AppRoute 或根页的 onAppear，
                //    状态机必须按旧 stackID 全部过滤，既不能覆写 .home 高亮，也不能误将新栈标为已挂载。
                state.handleDestinationAppear(entry.page, for: stackBeforePush)
                state.handleDestinationAppear(.speaking, for: stackBeforePush)
                state.handleDestinationAppear(readerPage, for: stackBeforePush)
                state.handleAppRouteAppear(.notebook, for: stackBeforePush)
                state.handleAppRouteAppear(.statistics, for: stackBeforePush)
                state.handleRootAppear(for: stackBeforePush)
                XCTAssertEqual(state.highlightedTab, .home, "\(stepLabel)：旧栈延迟 onAppear 不得覆写首页 .home 高亮")
                XCTAssertEqual(state.mountedStackID, stackBeforePush, "\(stepLabel)：旧栈根页回调不得将新栈误标为已挂载")
                XCTAssertFalse(state.isReadyForNavigation, "\(stepLabel)：旧栈回调后仍应保持等待新栈挂载")

                // 8. 只有携带全新 rebuiltStackID 的根页 onAppear 才允许解锁新栈；
                //    且解锁后在空栈状态下若收到无意义的目的页回调，也必须因 path.isEmpty 被拦截。
                state.handleRootAppear(for: rebuiltStackID)
                XCTAssertEqual(state.mountedStackID, rebuiltStackID, "\(stepLabel)：新栈根页 onAppear 后应登记挂载完成")
                XCTAssertTrue(state.isReadyForNavigation, "\(stepLabel)：新栈挂载完成后应恢复允许导航")
                XCTAssertEqual(state.highlightedTab, .home)

                state.handleDestinationAppear(.speaking, for: rebuiltStackID)
                state.handleAppRouteAppear(.dictionary, for: rebuiltStackID)
                XCTAssertEqual(state.highlightedTab, .home, "\(stepLabel)：空栈状态下任何目的页 onAppear 均不得改写 .home 高亮")
            }
        }

        // 脱敏保护断言：全部面包屑只允许出现静态路由名称，绝不能泄漏课文 ID、课程 ID 或中文标题。
        let joinedBreadcrumbs = breadcrumbs.joined(separator: "\n")
        XCTAssertFalse(joinedBreadcrumbs.contains("20"), "脱敏面包屑不得包含课文 ID")
        XCTAssertFalse(joinedBreadcrumbs.contains("7"), "脱敏面包屑不得包含课程 ID")
        XCTAssertFalse(joinedBreadcrumbs.contains("测试课程"), "脱敏面包屑不得包含课程标题")
    }

    /// 覆盖跨 Tab 清理、二级 AppRoute 导航与系统右滑返回的状态机不变量：
    /// 1. 模拟无阅读历史时“首页 -> 练习中心 -> showAllCourses() 切去课文 Tab -> 点回首页 Tab -> 再进快捷练习”；
    /// 2. 模拟“首页栈内口语页 -> 跨 Tab 切去聊天 -> 拦截旧栈延迟回调 -> 切回首页 -> 进入语法”；
    /// 3. 模拟多级栈与二级 AppRoute（学习历史 -> 生词本）配合系统右滑返回 `syncPathCount` 逐层回退；
    /// 4. 模拟预推入子页（`initialPages`）场景下根页 `handleRootAppear` 只登记挂载、不冲掉子页高亮。
    func testCrossTabResetShowAllCoursesAndSystemBackSyncPreserveInvariants() {
        var breadcrumbs: [String] = []
        let state = HomeNavigationState { breadcrumbs.append($0) }
        state.handleRootAppear(for: state.stackID)

        // 场景 A：无阅读历史时从首页进入练习中心(.practice)，再触发 showAllCourses() 切去课文 Tab。
        // RootTabView.showAllCourses() 会先调用 homeNavigation.resetToRoot() 清掉首页栈残留。
        XCTAssertTrue(state.push(.practice))
        XCTAssertEqual(state.pushedPages, [.practice])
        let stackBeforeCourses = state.stackID

        state.resetToRoot()
        let stackOnLessons = state.stackID
        XCTAssertNotEqual(stackOnLessons, stackBeforeCourses, "showAllCourses 清理非空首页栈时应更换 stackID")
        XCTAssertTrue(state.path.isEmpty)
        XCTAssertTrue(state.pushedPages.isEmpty)
        XCTAssertEqual(state.highlightedTab, .home)

        // 切去课文 Tab 期间，旧首页栈若延迟触发练习中心/根页 onAppear，必须全部拦截。
        state.handleDestinationAppear(.practice, for: stackBeforeCourses)
        state.handleRootAppear(for: stackBeforeCourses)
        XCTAssertEqual(state.highlightedTab, .home)
        XCTAssertFalse(state.isReadyForNavigation)

        // 从课文 Tab 点击底部“首页”Tab 切回：selectTab(.home) 再次调用 resetToRoot() 必须幂等，不重复换代。
        let breadcrumbsBeforeReturnHome = breadcrumbs.count
        state.resetToRoot()
        XCTAssertEqual(state.stackID, stackOnLessons, "首页栈已清理干净，切回首页 Tab 时不应再次多余重建")
        XCTAssertEqual(breadcrumbs.count, breadcrumbsBeforeReturnHome)

        // 回到首页后新栈挂载完成，随即推入“口语”成功。
        state.handleRootAppear(for: stackOnLessons)
        XCTAssertTrue(state.isReadyForNavigation)
        XCTAssertTrue(state.push(.speaking))
        XCTAssertEqual(state.highlightedTab, .chat)

        // 场景 B：在首页栈的“口语”页跨 Tab 切去“聊天”（selectTab(.chat) 先重置首页栈），
        // 拦截旧栈口语延迟回调后，切回“首页”（幂等）并完成新栈挂载，再进入“语法”应成功。
        let stackBeforeChat = state.stackID
        state.resetToRoot()
        let stackAfterChat = state.stackID
        XCTAssertNotEqual(stackAfterChat, stackBeforeChat)
        state.handleDestinationAppear(.speaking, for: stackBeforeChat)
        XCTAssertEqual(state.highlightedTab, .home, "跨 Tab 切走后旧栈口语回调不得覆写首页高亮")

        state.resetToRoot()
        XCTAssertEqual(state.stackID, stackAfterChat, "切回首页时根栈已空，不应二次重建")
        state.handleRootAppear(for: stackAfterChat)
        XCTAssertTrue(state.push(.grammar))
        XCTAssertEqual(state.pushedPages, [.grammar])
        XCTAssertEqual(state.highlightedTab, .home)

        // 场景 C：多级推入 + 二级 AppRoute（不写入 pushedPages，仅追加在 path 上）+ 系统右滑逐层返回。
        XCTAssertTrue(state.push(.app(.learningHistory)))
        XCTAssertEqual(state.path.count, 2)
        XCTAssertEqual(state.pushedPages, [.grammar, .app(.learningHistory)])
        XCTAssertEqual(state.highlightedTab, .me)

        // 模拟学习历史内部通过 NavigationLink(value: AppRoute.notebook) 再压入一层生词本。
        state.path.append(AppRoute.notebook)
        state.handleAppRouteAppear(.notebook, for: stackAfterChat)
        XCTAssertEqual(state.path.count, 3)
        XCTAssertEqual(state.pushedPages.count, 2, "二级 AppRoute 不进入 pushedPages，但 path 层数应为 3")
        XCTAssertEqual(state.highlightedTab, .study, "当前栈的二级生词本页面应将底栏高亮切到 .study")

        // 模拟系统返回一层（退回学习历史）：path.count 回到 2，与 pushedPages 对齐后高亮恢复 .me，且不换 stackID。
        state.path.removeLast()
        state.syncPathCount(state.path.count)
        XCTAssertEqual(state.pushedPages, [.grammar, .app(.learningHistory)])
        XCTAssertEqual(state.highlightedTab, .me)
        XCTAssertEqual(state.stackID, stackAfterChat, "系统返回手势不应更换 stackID")

        // 模拟系统再返回一层（退回语法）以及退回首页根页。
        state.path.removeLast()
        state.syncPathCount(state.path.count)
        XCTAssertEqual(state.pushedPages, [.grammar])
        XCTAssertEqual(state.highlightedTab, .home)

        state.path.removeLast()
        state.syncPathCount(state.path.count)
        XCTAssertTrue(state.pushedPages.isEmpty)
        XCTAssertEqual(state.highlightedTab, .home)
        XCTAssertEqual(state.stackID, stackAfterChat)

        // 场景 D：带预推入子页（如深链或截图模式）初始化时，根页 onAppear 只登记挂载，不得把子页高亮冲回 .home。
        let prefilledState = HomeNavigationState(initialPages: [.practice, .speaking]) { _ in }
        XCTAssertEqual(prefilledState.highlightedTab, .chat)
        prefilledState.handleRootAppear(for: prefilledState.stackID)
        XCTAssertEqual(prefilledState.mountedStackID, prefilledState.stackID)
        XCTAssertTrue(prefilledState.isReadyForNavigation)
        XCTAssertEqual(prefilledState.highlightedTab, .chat, "栈非空时根页 onAppear 不得重置子页底栏高亮")
    }

    /// 最小化冒烟测试：
    /// 仅验证真实 `RootTabView` 与外部注入的 `HomeNavigationState`、`RootTabTestDriver` 可以正常装配进
    /// `UIHostingController` 且初始状态干净，不挂起临时窗口，也不等待任何模拟器 `onAppear` 或异步网络回调。
    func testRootTabViewMinimalSmokeAssemblesWithHomeNavigationState() {
        let store = InMemoryTokenStore()
        let client = APIClient(tokenStore: store)
        let session = AuthSession(tokenStore: store, service: AuthService(client: client))
        let history = LessonHistoryStore()
        let homeNavigation = HomeNavigationState { _ in }
        let driver = RootTabTestDriver()

        let rootView = RootTabView(
            service: StudyService(client: client),
            history: history,
            initialTab: .home,
            homeNavigation: homeNavigation,
            testDriver: driver
        )
        .environmentObject(session)

        let controller = UIHostingController(rootView: rootView)
        XCTAssertNotNil(controller.view, "RootTabView 宿主控制器应成功构建根视图")
        XCTAssertTrue(homeNavigation.path.isEmpty)
        XCTAssertTrue(homeNavigation.pushedPages.isEmpty)
        XCTAssertEqual(homeNavigation.highlightedTab, .home)
        XCTAssertNil(homeNavigation.mountedStackID)
        XCTAssertTrue(homeNavigation.isReadyForNavigation)
        XCTAssertFalse(driver.isReady, "未上屏前测试驱动器不应提前绑定")
    }
}

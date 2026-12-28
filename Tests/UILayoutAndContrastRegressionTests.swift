#if DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import EnglishLearning

/// 对应 2026-12-21 iOS 截图评估 7 条 UI 问题的自动化回归测试：
/// 1. 颜色对比度回归（#1 登录页辅助文案 textTertiary、#6 全局开关关闭态轨道色明暗双模）；
/// 2. 真实 UIHostingController + 393×852 标准 iPhone 窗口布局回归：
///    - #2 首页「我的课程」首条课程行完整落在 Tab 栏上方；
///    - #3a 闪卡大屏正面舒适最大高度居中且绝不泄露释义或评分；
///    - #3c 盲听卡片在阅读视口中段垂直居中并呈现当前句进度；
///    - #4 词汇配对 10 词局首屏整整齐齐展示 8 行且不存在被 Tab 栏腰斩的半切卡片；
///    - #5 单词详情底部「标记为已掌握」与滚动内容底边保留 ≥ 28pt 呼吸空间；
///    - #7 查词页静默加载 6 个词库快捷标签且标签接口失败时不阻塞搜索结果。
@MainActor
final class UILayoutAndContrastRegressionTests: XCTestCase {
    /// 类级常驻离线调试种子 URLSession（统一由 DebugSeedURLProtocol 拦截，绝不触碰外部网络）：
    /// 遵循 RootTabNavigationContainerTests 的防崩溃实践，不在单个用例结束时 invalidate session，
    /// 避免窗口拆除瞬间 SwiftUI 晚到的 `.task` 抛出 `Task created in a session that has been invalidated`。
    private static let sharedSeedSession: URLSession = DebugSeedURLProtocol.makeSeedSession()

    // MARK: - #1 & #6：明暗双模颜色对比度校验

    func testReadableTertiaryTextAndOffToggleTrackContrastInLightAndDarkModes() throws {
        // 1. 问题 #1：验证登录页副标题与输入提示使用的 textTertiary 在浅色/深色背景与灰卡上均满足 WCAG AA（≥ 4.5:1）。
        for style in [UIUserInterfaceStyle.light, .dark] {
            let textColor = resolvedUIColor(Tokens.Colors.textTertiary, style: style)
            let background = resolvedUIColor(Tokens.Colors.background, style: style)
            let card = resolvedUIColor(Tokens.Colors.card, style: style)

            let ratioOnBackground = contrastRatio(foreground: textColor, over: background)
            let ratioOnCard = contrastRatio(foreground: textColor, over: card)
            XCTAssertGreaterThanOrEqual(
                ratioOnBackground, 4.5,
                "样式 \(style.rawValue)：textTertiary 在 background 上的对比度必须 ≥ 4.5:1，实际为 \(ratioOnBackground)"
            )
            XCTAssertGreaterThanOrEqual(
                ratioOnCard, 4.5,
                "样式 \(style.rawValue)：textTertiary 在 card 上的对比度必须 ≥ 4.5:1，实际为 \(ratioOnCard)"
            )
        }

        // 2. 问题 #6：验证 AppToggleStyle 关闭态轨道色在浅色与深色 card 表面上均明显高于旧版 border，
        //    同时浅色模式下与纯白滑块（onPrimary）也具备清晰可见的边缘区分，避免“浅灰叠浅灰”隐身。
        let lightCard = resolvedUIColor(Tokens.Colors.card, style: .light)
        let lightOffTrack = resolvedUIColor(AppToggleStyle.offTrackFill, style: .light)
        let lightOldBorder = resolvedUIColor(Tokens.Colors.border, style: .light)
        let lightThumb = resolvedUIColor(Tokens.Colors.onPrimary, style: .light)

        let lightOffVsCard = contrastRatio(foreground: lightOffTrack, over: lightCard)
        let lightOldVsCard = contrastRatio(foreground: lightOldBorder, over: lightCard)
        let lightThumbVsTrack = contrastRatio(
            foreground: lightThumb,
            over: composite(foreground: lightOffTrack, over: lightCard)
        )
        XCTAssertGreaterThan(
            lightOffVsCard, lightOldVsCard + 0.4,
            "浅色模式下新关闭态轨道对比度（\(lightOffVsCard)）应显著高于旧 border（\(lightOldVsCard)）"
        )
        XCTAssertGreaterThanOrEqual(lightOffVsCard, 1.5, "浅色关闭态轨道在灰卡上应清晰可辨")
        XCTAssertGreaterThanOrEqual(lightThumbVsTrack, 1.6, "浅色关闭态下纯白滑块与灰色轨道应清晰可辨")

        let darkCard = resolvedUIColor(Tokens.Colors.card, style: .dark)
        let darkOffTrack = resolvedUIColor(AppToggleStyle.offTrackFill, style: .dark)
        let darkOldBorder = resolvedUIColor(Tokens.Colors.border, style: .dark)
        let darkOffVsCard = contrastRatio(foreground: darkOffTrack, over: darkCard)
        let darkOldVsCard = contrastRatio(foreground: darkOldBorder, over: darkCard)
        XCTAssertGreaterThan(
            darkOffVsCard, darkOldVsCard + 0.4,
            "深色模式下新关闭态轨道对比度（\(darkOffVsCard)）应显著高于旧 border（\(darkOldVsCard)）"
        )
        XCTAssertGreaterThanOrEqual(darkOffVsCard, 2.0, "深色关闭态轨道在深灰卡上应清晰可辨")

        // 3. 核对 trackFill 状态路由：开启态保持 Speaker 主蓝，关闭态和禁用态分别取对应派生灰。
        XCTAssertEqual(
            resolvedRGBA(AppToggleStyle.trackFill(isOn: true, isEnabled: true), style: .light),
            resolvedRGBA(Tokens.Colors.primary, style: .light)
        )
        XCTAssertEqual(
            resolvedRGBA(AppToggleStyle.trackFill(isOn: false, isEnabled: true), style: .light),
            resolvedRGBA(AppToggleStyle.offTrackFill, style: .light)
        )
        XCTAssertEqual(
            resolvedRGBA(AppToggleStyle.trackFill(isOn: false, isEnabled: false), style: .light),
            resolvedRGBA(AppToggleStyle.disabledOffTrackFill, style: .light)
        )
    }

    /// 目录搜索沿用普通输入的外标签与热区。比较真实控件而非截图像素，
    /// 避免把模拟器的模糊效果、屏幕倍率或系统字体差异误判为布局失败。
    func testCatalogGlassOnlyChangesInputBackground() {
        let proposal = CGSize(width: 230, height: 1_000)
        for size in [DynamicTypeSize.large, .accessibility3] {
            func measure(_ role: GlassContentRole?) -> CGSize {
                let field = TextField("查找课文", text: .constant("lesson"))
                    .speakerInputStyle(label: "查找课文", surfaceRole: role)
                    .environment(\.dynamicTypeSize, size)
                    .fixedSize(horizontal: false, vertical: true)
                return UIHostingController(rootView: field).sizeThatFits(in: proposal)
            }
            let original = measure(nil)
            let glass = measure(.fixedSearch)
            XCTAssertEqual(glass.width, original.width, accuracy: 0.5)
            XCTAssertEqual(glass.height, original.height, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(glass.height, Tokens.TabBar.minimumTouchSize)
        }
    }

    // MARK: - #2：首页「我的课程」首条完整落于 Tab 栏上方

    func testHomeFirstCourseRowRemainsCompletelyAboveTabBarOnStandardPhone() async throws {
        let context = SessionContext()
        let (client, session) = makeSeedClient(context: context)
        let suiteName = "UILayoutRegression.Home.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let history = LessonHistoryStore(defaults: defaults, origin: "https://debug-seed.invalid")
        history.activate(username: "demo", token: DebugSeedLaunch.seedToken)
        // 先记已完成课、再记学习中课，确保 entries.first 是进行中课文，触发首屏「继续学习」卡渲染。
        history.record(DebugSeedFixtures.completedLessonDetail, generation: history.generation)
        history.record(DebugSeedFixtures.learningLessonDetail, generation: history.generation)

        let studyService = StudyService(client: client)
        let today = TodayModel(service: studyService)
        let study = StudyModel(service: studyService)
        let lessonsService = LessonsService(client: client, history: history)
        let chat = ChatListModel(service: ChatService(client: client))
        let navigation = HomeNavigationState { _ in }

        let rootView = RootTabLayout {
            HomeView(
                model: today,
                service: lessonsService,
                history: history,
                study: study,
                chat: chat,
                navigationClient: client.scopedToCurrentSession(),
                navigation: navigation,
                showAllCourses: {},
                showChatHistory: {},
                startStudy: {}
            )
        } bar: {
            RootTabBarDock(selection: .constant(.home))
                .uiLayoutMeasured("test.tabbar")
        }

        let (window, controller) = try hostOnStandardPhone(rootView, session: session)
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        try await waitUntil(window, stage: "首页课程行与底部 Tab 栏就位") {
            self.measuredView("home.course.\(DebugSeedFixtures.primaryCourseID)", in: window) != nil
                && self.measuredView("test.tabbar", in: window) != nil
                && (try? self.measuredFrame("home.course.\(DebugSeedFixtures.primaryCourseID)", in: window).height) ?? 0 >= 58
        }

        let firstCourseFrame = try measuredFrame("home.course.\(DebugSeedFixtures.primaryCourseID)", in: window)
        let tabBarFrame = try measuredFrame("test.tabbar", in: window)

        XCTAssertGreaterThanOrEqual(firstCourseFrame.height, 58, "第一条课程行应保持完整 60pt 规格，不能被压缩")
        XCTAssertLessThanOrEqual(
            firstCourseFrame.maxY, tabBarFrame.minY + 1,
            "首页「我的课程」首条课程必须完整位于 Tab 栏上方：course=\(firstCourseFrame)，tabBar=\(tabBarFrame)"
        )

        await tearDownHost(window, controller: controller, context: context)
    }

    // MARK: - #3a：大屏闪卡正面受控上移且严守不泄题

    func testFlashcardFrontOnLargeScreenLiftsCardAndNeverLeaksAnswer() async throws {
        let context = SessionContext()
        let (client, session) = makeSeedClient(context: context)
        let study = StudyModel(service: StudyService(client: client))
        await study.loadIfNeeded()

        let rootView = RootTabLayout {
            StudyView(model: study)
        } bar: {
            RootTabBarDock(selection: .constant(.study))
                .uiLayoutMeasured("test.tabbar")
        }

        let (window, controller) = try hostOnStandardPhone(rootView, session: session)

        try await waitUntil(window, stage: "大屏闪卡正面与底栏就位") {
            self.studyMeasuredView("study.flashcard", in: window) != nil
                && self.studyMeasuredView("study.word", in: window) != nil
                && self.studyMeasuredView("study.pronunciation", in: window) != nil
                && self.measuredView("test.tabbar", in: window) != nil
        }

        let cardFrame = try studyMeasuredFrame("study.flashcard", in: window)
        let tabBarFrame = try measuredFrame("test.tabbar", in: window)

        // 严守正面不泄题规则：翻面前绝不渲染答案与任何评分按钮。
        XCTAssertNil(studyMeasuredView("study.answer", in: window), "闪卡正面绝不能创建答案视图")
        for rating in StudyRating.allCases {
            XCTAssertNil(studyMeasuredView("study.rating.\(rating.rawValue)", in: window), "闪卡正面绝不能提前显示评分按钮")
        }

        // 正面卡片保持舒适高度上限；只移动卡片本身，header、mode 和 progress 都留在原位。
        let areaFrame = try measuredFrame("study.cardArea", in: window)
        let progressFrame = try studyMeasuredFrame("study.progress", in: window)
        XCTAssertGreaterThanOrEqual(cardFrame.minY, progressFrame.maxY - 1, "上移不得撞进进度行")
        XCTAssertEqual(cardFrame.midY, areaFrame.midY - Tokens.Flashcard.frontLift, accuracy: 2,
                       "只在有足够空白时，非沉浸正面卡片中心上移 24pt")
        XCTAssertGreaterThanOrEqual(cardFrame.height, 320, "大屏闪卡正面高度应舒展")
        XCTAssertLessThanOrEqual(cardFrame.height, 452, "大屏闪卡正面高度应受 450pt 舒适上限约束，实际为 \(cardFrame.height)")
        XCTAssertLessThanOrEqual(cardFrame.maxY, tabBarFrame.minY + 1, "闪卡底部不得越过底栏")

        await tearDownHost(window, controller: controller, context: context)
    }

    // MARK: - #3c：盲听页垂直居中并展示真实句序进度

    func testLessonBlindModeCentersCardVerticallyAndShowsProgress() async throws {
        let context = SessionContext()
        let (client, session) = makeSeedClient(context: context)
        let lessonsService = LessonsService(client: client)

        let rootView = NavigationStack {
            LessonView(
                lessonId: DebugSeedFixtures.primaryLessonID,
                courseId: DebugSeedFixtures.primaryCourseID,
                courseTitle: DebugSeedFixtures.primaryCourse.title,
                service: lessonsService,
                initialBlindMode: true
            )
        }

        let (window, controller) = try hostOnStandardPhone(rootView, session: session)

        try await waitUntil(window, stage: "盲听卡片加载并完成居中布局") {
            guard let card = self.measuredView("lesson.blindNotice", in: window) else { return false }
            let frame = card.convert(card.bounds, to: window)
            return frame.height >= 230
        }

        let cardFrame = try measuredFrame("lesson.blindNotice", in: window)
        let safe = controller.view.safeAreaLayoutGuide.layoutFrame
        // 盲听卡不应紧贴页头顶部（页头约 56pt），应落在安全区中段附近。
        XCTAssertGreaterThan(
            cardFrame.minY, safe.minY + 110,
            "盲听卡片应垂直居中而非贴顶：card=\(cardFrame)，safe=\(safe)"
        )
        XCTAssertLessThan(
            cardFrame.maxY, safe.maxY - 80,
            "盲听卡片底边应留出底部播放器空间：card=\(cardFrame)，safe=\(safe)"
        )

        // 核对底层 LessonDetail 种子数据对应的真实句序进度（第 2 / 4 句）。
        let detail = try await lessonsService.lesson(id: DebugSeedFixtures.primaryLessonID)
        XCTAssertEqual(detail.sentences.count, 4)
        XCTAssertEqual(detail.progress?.sentenceIndex, 1)

        await tearDownHost(window, controller: controller, context: context)
    }

    // MARK: - #4：词汇配对首屏 8 行完整可见、无半切腰斩卡片

    func testMatchingTenWordRoundFitsEightCompleteRowsWithoutHalfCutCard() async throws {
        let context = SessionContext()
        let (client, session) = makeSeedClient(context: context)
        let matchingService = MatchingService(client: client)

        let rootView = RootTabLayout {
            PushedDetailHost(rootTitle: "首页") {
                MatchingView(service: matchingService, debugAutoStart: true)
            }
        } bar: {
            RootTabBarDock(selection: .constant(.home))
                .uiLayoutMeasured("test.tabbar")
        }

        let (window, controller) = try hostOnStandardPhone(rootView, session: session)

        try await waitUntil(window, stage: "词汇配对 10 行卡片与底栏就位") {
            let wordCards = self.allMeasuredViews(prefix: "matching.word.", in: window)
            let hasTabBar = self.measuredView("test.tabbar", in: window) != nil
            return wordCards.count == 10 && hasTabBar && wordCards.allSatisfy { $0.bounds.height >= 60 }
        }

        let tabBarFrame = try measuredFrame("test.tabbar", in: window)
        let sortedFrames = allMeasuredViews(prefix: "matching.word.", in: window)
            .map { $0.convert($0.bounds, to: window) }
            .sorted { $0.minY < $1.minY }

        XCTAssertEqual(sortedFrames.count, 10)
        // 首屏前 8 行卡片必须全部完整位于 Tab 栏上方。
        let eighthRow = sortedFrames[7]
        XCTAssertLessThanOrEqual(
            eighthRow.maxY, tabBarFrame.minY + 1.5,
            "词汇配对第 8 行卡片应完整位于 Tab 栏上方：row8=\(eighthRow)，tabBar=\(tabBarFrame)"
        )

        // 严查全部 10 行：不得存在跨在 Tab 栏上沿（被切掉一半）的卡片。
        for (index, rect) in sortedFrames.enumerated() {
            let completelyAbove = rect.maxY <= tabBarFrame.minY + 1.5
            let completelyBelowFold = rect.minY >= tabBarFrame.minY - 1.5
            XCTAssertTrue(
                completelyAbove || completelyBelowFold,
                "第 \(index + 1) 行卡片被 Tab 栏腰斩：rect=\(rect)，tabBar=\(tabBarFrame)"
            )
        }

        await tearDownHost(window, controller: controller, context: context)
    }

    // MARK: - #5：单词详情底部保留充足呼吸空间

    func testWordDetailDisclosureKeepsSystemCardEndpoints() {
        // 同一宽度、字号和正文下，用改动前的系统控件作基准。分别测两端，
        // 既能发现重复的玻璃内距，也能发现只在展开时才出现的正文裁切。
        let proposal = CGSize(width: 288, height: 10_000)
        let body = Text("词条信息与原始词形数据应随辅助字号自然换行，不压缩正文。")
            .fixedSize(horizontal: false, vertical: true)
        for size in [DynamicTypeSize.large, .accessibility3] {
            var heights: [CGFloat] = []
            for expanded in [false, true] {
                let original = DisclosureGroup("词条信息", isExpanded: .constant(expanded)) {
                    body.padding(.top, Tokens.Spacing.xs)
                }
                .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                .glassCard()
                .environment(\.dynamicTypeSize, size)
                let card = WordDetailDisclosureCard(title: "词条信息", isExpanded: .constant(expanded)) { body }
                    .environment(\.dynamicTypeSize, size)
                let expected = UIHostingController(rootView: original).sizeThatFits(in: proposal)
                let actual = UIHostingController(rootView: card).sizeThatFits(in: proposal)
                XCTAssertEqual(actual.width, expected.width, accuracy: 0.5)
                XCTAssertEqual(actual.height, expected.height, accuracy: 0.5)
                heights.append(actual.height)
            }
            XCTAssertGreaterThan(heights[1], heights[0], "展开后必须为正文分配额外高度")
        }
    }

    func testWordDetailLeavesGenerousBottomBreathingSpaceAboveTabBar() async throws {
        let context = SessionContext()
        let (client, session) = makeSeedClient(context: context)
        let dictionaryService = DictionaryService(client: client)

        let rootView = RootTabLayout {
            PushedDetailHost(rootTitle: "单词") {
                DictionaryWordDetailView(
                    wordID: DebugSeedFixtures.primaryWordID,
                    service: dictionaryService
                )
            }
        } bar: {
            RootTabBarDock(selection: .constant(.study))
                .uiLayoutMeasured("test.tabbar")
        }

        let (window, controller) = try hostOnStandardPhone(rootView, session: session)

        try await waitUntil(window, stage: "单词详情页与底部已掌握按钮就位") {
            guard let master = self.measuredView("dictionary.master", in: window),
                  let content = self.measuredView("dictionary.detail.content", in: window) else { return false }
            return master.bounds.height >= 44 && content.bounds.height > master.bounds.height
        }

        let masterFrame = try measuredFrame("dictionary.master", in: window)
        let contentFrame = try measuredFrame("dictionary.detail.content", in: window)
        let bottomBreathingSpace = contentFrame.maxY - masterFrame.maxY

        // 底部 padding 已由 16pt 提升为 32pt，断言至少留出 28pt 清晰呼吸空间。
        XCTAssertGreaterThanOrEqual(
            bottomBreathingSpace, 28,
            "单词详情底部「标记为已掌握」按钮与内容底边应保留 ≥ 28pt 呼吸空间，实际为 \(bottomBreathingSpace)"
        )

        await tearDownHost(window, controller: controller, context: context)
    }

    // MARK: - #7：查词页快捷标签静默加载与异常降级

    func testDictionaryLookupLoadsQuickTagsAndGracefullyDegradesOnTagsFailure() async throws {
        // 场景 A：种子模式下能拉到 6 个原始词库标签，且前缀 "res" 稳定命中 ≥ 5 条词条。
        let context = SessionContext()
        let (client, _) = makeSeedClient(context: context)
        let service = DictionaryService(client: client)
        let tagsModel = DictionaryTagsModel(fetch: service.tags)
        await tagsModel.loadIfNeeded()
        XCTAssertEqual(tagsModel.tags.count, 6)
        XCTAssertEqual(tagsModel.tags.prefix(6).map(\.tag), ["cet4", "cet6", "ielts", "toefl", "ky", "gre"])

        let searchModel = DictionarySearchModel(fetch: service.search, debounce: {})
        await searchModel.search("res")
        XCTAssertEqual(searchModel.phase, .results)
        XCTAssertGreaterThanOrEqual(searchModel.results.count, 5)

        // 场景 B：当 /api/v1/word-tags 返回 500 时，快捷标签模型记录错误供静默降级，搜索功能不受任何影响。
        let harness = try NetworkTestHarness { request in
            if request.url?.path == "/api/v1/word-tags" {
                return MockHTTPResponse(statusCode: 500, chunks: [Data(#"{"message":"tags unavailable"}"#.utf8)])
            }
            return MockHTTPResponse(
                statusCode: 200,
                chunks: [Data(#"[{"id":"5001","word":"resilient","phonetic":"rɪˈzɪliənt","translation":"adj. 有韧性的"}]"#.utf8)]
            )
        }
        let degradedContext = SessionContext()
        let degradedClient = APIClient(
            tokenStore: InMemoryTokenStore(token: "degraded-token"),
            session: harness.session,
            baseURL: harness.baseURL,
            notificationCenter: NotificationCenter(),
            sessionContext: degradedContext
        )
        let degradedService = DictionaryService(client: degradedClient)
        let degradedTags = DictionaryTagsModel(fetch: degradedService.tags)
        let degradedSearch = DictionarySearchModel(fetch: degradedService.search, debounce: {})

        await degradedTags.loadIfNeeded()
        XCTAssertTrue(degradedTags.tags.isEmpty, "标签接口失败时不应展示伪造快捷标签")
        await degradedSearch.search("res")
        XCTAssertEqual(degradedSearch.phase, .results, "标签接口失败不得影响查词主流程")
        XCTAssertEqual(degradedSearch.results.map(\.word), ["resilient"])
    }

    // MARK: - 颜色对比度计算辅助函数（WCAG 2.1 标准相对亮度公式）

    private struct RGBA: Equatable {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat
    }

    private func resolvedUIColor(_ color: Color, style: UIUserInterfaceStyle) -> UIColor {
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
    }

    private func resolvedRGBA(_ color: Color, style: UIUserInterfaceStyle) -> RGBA {
        let uiColor = resolvedUIColor(color, style: style)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBA(
            r: (r * 1000).rounded() / 1000,
            g: (g * 1000).rounded() / 1000,
            b: (b * 1000).rounded() / 1000,
            a: (a * 1000).rounded() / 1000
        )
    }

    /// 将带透明度的前景色按标准 Source-Over 公式合成到不透明背景色上。
    private func composite(foreground: UIColor, over background: UIColor) -> UIColor {
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        foreground.getRed(&fr, green: &fg, blue: &fb, alpha: &fa)
        background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let r = fr * fa + br * (1 - fa)
        let g = fg * fa + bg * (1 - fa)
        let b = fb * fa + bb * (1 - fa)
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    /// 按 WCAG 2.1 定义计算相对亮度并得出对比度比值（范围 1.0 ～ 21.0）。
    private func contrastRatio(foreground: UIColor, over background: UIColor) -> Double {
        let blended = composite(foreground: foreground, over: background)
        let l1 = relativeLuminance(blended)
        let l2 = relativeLuminance(background)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func relativeLuminance(_ color: UIColor) -> Double {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        func linear(_ channel: CGFloat) -> Double {
            let value = Double(channel)
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    // MARK: - 真实 393×852 窗口托管与坐标测量辅助工具

    private func makeSeedClient(context: SessionContext) -> (APIClient, AuthSession) {
        let tokenStore = InMemoryTokenStore(token: DebugSeedLaunch.seedToken)
        let client = APIClient(
            tokenStore: tokenStore,
            session: Self.sharedSeedSession,
            notificationCenter: NotificationCenter(),
            sessionContext: context
        )
        let session = AuthSession(
            tokenStore: tokenStore,
            service: AuthService(client: client),
            sessionContext: context
        )
        return (client, session)
    }

    /// 将目标 SwiftUI 页面挂载在标准 iPhone 16 尺寸（393×852pt）的真实 UIWindow 中，
    /// 并对齐标准顶部/底部安全区（59pt / 34pt），确保不同 CI 模拟器机型下结果一致。
    private func hostOnStandardPhone<Content: View>(
        _ content: Content,
        session: AuthSession
    ) throws -> (UIWindow, UIHostingController<AnyView>) {
        let controller = UIHostingController(rootView: AnyView(content.environmentObject(session)))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        controller.additionalSafeAreaInsets.top = max(0, 59 - window.safeAreaInsets.top)
        controller.additionalSafeAreaInsets.bottom = max(0, 34 - window.safeAreaInsets.bottom)
        window.layoutIfNeeded()
        return (window, controller)
    }

    private func tearDownHost(
        _ window: UIWindow,
        controller: UIHostingController<AnyView>,
        context: SessionContext
    ) async {
        context.advance()
        controller.rootView = AnyView(EmptyView())
        window.layoutIfNeeded()
        window.isHidden = true
        window.rootViewController = nil
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    private func descendants(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

    private func measuredView(_ identifier: String, in window: UIWindow) -> UIView? {
        descendants(window).first { $0.accessibilityIdentifier == "ui.measure.\(identifier)" }
    }

    private func allMeasuredViews(prefix: String, in window: UIWindow) -> [UIView] {
        descendants(window).filter { $0.accessibilityIdentifier?.hasPrefix("ui.measure.\(prefix)") == true }
    }

    private func measuredFrame(_ identifier: String, in window: UIWindow) throws -> CGRect {
        let view = try XCTUnwrap(measuredView(identifier, in: window), "未找到布局测量锚点：\(identifier)")
        return view.convert(view.bounds, to: window)
    }

    private func studyMeasuredView(_ identifier: String, in window: UIWindow) -> UIView? {
        descendants(window).first { $0.accessibilityIdentifier == "study.measure.\(identifier)" }
    }

    private func studyMeasuredFrame(_ identifier: String, in window: UIWindow) throws -> CGRect {
        let view = try XCTUnwrap(studyMeasuredView(identifier, in: window), "未找到学习布局测量锚点：\(identifier)")
        return view.convert(view.bounds, to: window)
    }

    private func waitUntil(_ window: UIWindow, stage: String, matches: () -> Bool) async throws {
        for _ in 0..<150 {
            window.layoutIfNeeded()
            if matches() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("布局回归测试未在时限内完成：\(stage)")
        throw CancellationError()
    }
}

/// 模拟二级详情页的标准 NavigationStack 宿主（与 DebugRouteHostView 一致使用可变 @State 路径，
/// 避免 `.constant([true])` 在部分 iOS 版本下触发布局警告）。
private struct PushedDetailHost<Destination: View>: View {
    let rootTitle: String
    @ViewBuilder let destination: () -> Destination
    @State private var path: [Bool] = [true]

    var body: some View {
        NavigationStack(path: $path) {
            Color.clear
                .background(Tokens.Colors.background)
                .navigationTitle(rootTitle)
                .navigationDestination(for: Bool.self) { _ in
                    destination()
                }
        }
        .tint(Tokens.Colors.primary)
    }
}
#endif

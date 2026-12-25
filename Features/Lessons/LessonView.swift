import Combine
import SwiftUI

/// 课文阅读页向外层 `NavigationStack(path:)` 推送的统一值类型路由：
/// 彻底取代原先挂在 `LessonReaderContent` 上的 3 个同级 `.navigationDestination(isPresented:)`，
/// 避免在已使用路径驱动的外层 `NavigationStack` 内混用多个布尔路由而触发 SwiftUI AttributeGraph 更新循环挂死。
enum LessonReaderDestination: Hashable, Identifiable {
    /// 逐句听写页：只携带纯值参数，具体 `DictationModel` 由 `LessonsService.dictationStore` 按 `(lessonId, version)` 缓存复用。
    case dictation(lessonId: String, version: Int, initialSentenceIndex: Int)
    /// 偏好设置页（从阅读偏好抽屉进入）。
    case settings
    /// 词典完整释义页（从课文点词查义卡片进入）。
    case wordDetail(wordID: String, source: DictionaryLessonSource)

    var id: Self { self }

    /// 归属的底部 Tab（供首页导航栈保持底栏高亮准确）。
    var tab: AppTab {
        switch self {
        case .dictation: return .lessons
        case .settings: return .me
        case .wordDetail: return .study
        }
    }

    /// 脱敏面包屑静态标识（不含任何课文 ID、词条 ID 或正文内容）。
    var breadcrumbName: String {
        switch self {
        case .dictation: return "lesson:dictation"
        case .settings: return "lesson:settings"
        case .wordDetail: return "lesson:wordDetail"
        }
    }
}

/// 供外层 `NavigationStack(path:)` 宿主注入的推栈动作环境键。
private struct PushLessonReaderDestinationKey: EnvironmentKey {
    static let defaultValue: ((LessonReaderDestination) -> Void)? = nil
}

extension EnvironmentValues {
    /// 当 `LessonView` 处于已注册 `LessonReaderDestination` 的外层 `NavigationStack(path:)` 中时，
    /// 直接把纯值路由追加到外层 `NavigationPath`；未注入（孤立预览或单测）时由 `LessonReaderContent` 回落至单一 `fullScreenCover`。
    var pushLessonReaderDestination: ((LessonReaderDestination) -> Void)? {
        get { self[PushLessonReaderDestinationKey.self] }
        set { self[PushLessonReaderDestinationKey.self] = newValue }
    }
}

/// 统一渲染 `LessonReaderDestination` 的目标视图：
/// 由 `LessonsView`、`HomeView`、`MeView` 与 `HubDestinationSheet` 共用，保证导航栏与底栏隐藏策略一致。
@MainActor
struct LessonReaderDestinationView: View {
    let destination: LessonReaderDestination
    let service: LessonsService

    var body: some View {
        switch destination {
        case let .dictation(lessonId, version, initialSentenceIndex):
            LessonDictationDestinationView(
                lessonId: lessonId,
                version: version,
                initialSentenceIndex: initialSentenceIndex,
                service: service
            )
            .modifier(LessonHidesRootTabBar())
            .toolbar(.visible, for: .navigationBar)

        case .settings:
            SettingsView(service: service.settingsService)
                .toolbar(.visible, for: .navigationBar)

        case let .wordDetail(wordID, source):
            DictionaryWordDetailView(
                wordID: wordID,
                service: service.dictionaryService,
                lessonSource: source
            )
            .toolbar(.visible, for: .navigationBar)
        }
    }
}

/// 逐句听写目标页容器：
/// - 正常从课文阅读页点击「听写」进入时，缓存 `service.dictationModel(lessonId:version:)` 必然命中，零等待直接渲染 `DictationView`；
/// - 若未来或单元测试通过纯值路径直接推入，则自动兜底拉取课文并准备 `DictationModel`。
@MainActor
private struct LessonDictationDestinationView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let lessonId: String
    let version: Int
    let initialSentenceIndex: Int
    let service: LessonsService
    @State private var loadedModel: DictationModel?
    @State private var failed = false
    @State private var retryCount = 0

    init(lessonId: String, version: Int, initialSentenceIndex: Int, service: LessonsService) {
        self.lessonId = lessonId
        self.version = version
        self.initialSentenceIndex = initialSentenceIndex
        self.service = service
        _loadedModel = State(initialValue: service.dictationModel(lessonId: lessonId, version: version))
    }

    var body: some View {
        Group {
            if let model = loadedModel ?? service.dictationModel(lessonId: lessonId, version: version) {
                DictationView(model: model, service: service)
                    .task { await model.loadSummary() }
            } else if failed {
                VStack(spacing: Tokens.Spacing.sm) {
                    Text("当前课文暂时无法进入听写。")
                        .foregroundStyle(palette.error.color)
                    Button("重试加载") {
                        failed = false
                        retryCount += 1
                    }
                    .buttonStyle(.appSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background.color)
            } else {
                ProgressView("正在准备听写…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.background.color)
            }
        }
        .task(id: retryCount) {
            guard loadedModel == nil, service.dictationModel(lessonId: lessonId, version: version) == nil else { return }
            do {
                let detail = try await service.lesson(id: lessonId)
                try Task.checkCancellation()
                loadedModel = service.prepareDictationModel(
                    lesson: detail,
                    explicitSentenceIndex: initialSentenceIndex,
                    currentSentenceIndex: initialSentenceIndex
                )
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

@MainActor
struct LessonView: View {
    @StateObject private var navigation: LessonNavigationModel
    let courseTitle: String
    private let courseId: String
    @State private var resolvedTitle: String?
    private let service: LessonsService
    // 从首页或练习中心进入时只改变本次阅读。状态放在课文 ID 外层，切换相邻课时不会丢失。
    @State private var entryBlindMode: Bool?

    init(lessonId: String, courseId: String, courseTitle: String, service: LessonsService,
         initialBlindMode: Bool? = nil) {
        _entryBlindMode = State(initialValue: initialBlindMode)
        self.courseId = courseId
        self.courseTitle = courseTitle
        self.service = service
        _navigation = StateObject(wrappedValue: LessonNavigationModel(
            lessonId: lessonId, courseId: courseId, service: service
        ))
    }

    var body: some View {
        // 仅根据已加载课文重新建正文；课程导航状态和连续阅读偏好留在此层。
        LessonPage(lessonId: navigation.lessonId, courseTitle: resolvedTitle ?? (courseTitle == "课程" ? "" : courseTitle),
                   service: service, navigation: navigation, entryBlindMode: $entryBlindMode)
            .id(navigation.lessonId)
            .modifier(LessonHidesRootTabBar())
            .onAppear { Task { await navigation.load() } }
            .task {
                guard courseTitle == "课程", resolvedTitle == nil else { return }
                // 历史记录只传入课程 ID 时，分页查找真实名称；找不到就保持空值，不编造课名。
                let pages = CursorListModel<LessonCourse>(failureMessage: "课程加载失败", fetch: service.courses)
                await pages.refresh()
                while !Task.isCancelled, pages.errorMessage == nil,
                      !pages.items.contains(where: { $0.id == courseId }), let cursor = pages.nextAfterId {
                    await pages.loadMore()
                    if pages.nextAfterId == cursor { break }
                }
                if !Task.isCancelled { resolvedTitle = pages.items.first { $0.id == courseId }?.title }
            }
    }
}

@MainActor
private struct LessonPage: View {
    @StateObject private var model: LessonModel
    @ObservedObject var navigation: LessonNavigationModel
    @EnvironmentObject private var session: AuthSession
    let courseTitle: String
    private let service: LessonsService
    @Binding var entryBlindMode: Bool?

    init(lessonId: String, courseTitle: String, service: LessonsService, navigation: LessonNavigationModel,
         entryBlindMode: Binding<Bool?>) {
        _entryBlindMode = entryBlindMode
        self.courseTitle = courseTitle
        self.service = service
        self.navigation = navigation
        _model = StateObject(wrappedValue: LessonModel(lessonId: lessonId, service: service))
    }

    var body: some View {
        // 舒适排版直接绑定到账号本机偏好，实现设置页、课文顶栏与阅读偏好抽屉三处实时双向同步。
        LessonReaderContent(model: model, preferences: session.readingPreferences,
                            navigation: navigation, courseTitle: courseTitle, service: service,
                            comfortable: Binding(
                                get: { session.readingPreferences.comfortableReading },
                                set: { session.readingPreferences.comfortableReading = $0 }
                            ),
                            entryBlindMode: $entryBlindMode)
    }
}

@MainActor
private struct LessonReaderContent: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    @ObservedObject var navigation: LessonNavigationModel
    @StateObject private var panels = LessonReaderPanels()
    @StateObject private var lookupViewport = LessonLookupViewport()
    /// 仅当 `LessonView` 处于未注入外层 `NavigationStack(path:)` 的孤立预览/测试环境时使用的单一兜底弹窗路由。
    @State private var fallbackDestination: LessonReaderDestination?
    /// 防双击重入标记：点击听写/设置/查词推栈后短暂锁住，返回课文 `onAppear` 时自动解除。
    @State private var isPushingDestination = false
    @State private var currentHeight: CGFloat = 0
    @State private var toast: String?
    @State private var toastID = UUID()
    /// 标记是否已按账号偏好初始化过当前课文播放器的默认倍速与单句循环，避免页面重现时覆盖用户课文内的临时三态切换。
    @State private var didApplyReadingDefaults = false
    @Environment(\.pushLessonReaderDestination) private var pushLessonReaderDestination
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    let courseTitle: String
    let service: LessonsService
    @Binding var comfortable: Bool
    @Binding var entryBlindMode: Bool?

    // 目录和历史仍用账号偏好。专项入口传入的 true / false 在首次绘制时就生效，避免先显示原文。
    private var blindMode: Bool { entryBlindMode ?? preferences.blindMode }
    private var blindBinding: Binding<Bool> {
        entryBlindMode == nil ? $preferences.blindMode : Binding(get: { blindMode }, set: { entryBlindMode = $0 })
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                LessonHeaderView(model: model, preferences: preferences, comfortable: $comfortable,
                                 openDictation: { openDictation() }, openOptions: { panels.active = .options },
                                 onCompleted: { notify("本课已完成，已更新学习统计") },
                                 entryBlindMode: blindBinding)
                    .disabled(panels.active != nil)
                lessonContent
                LessonPlayerControls(model: model, navigation: navigation, audio: model.audio,
                                     lookAhead: preferences.lookAhead, autoNext: preferences.autoNext,
                                     showSentences: { panels.active = .sentences },
                                     showSpeed: { panels.active = .speed }, onLoopChange: loopChanged)
                    // 阅读页占用根导航的完整安全区；这里只补到原型小屏 12pt 的最小底边距。
                    .padding(.bottom, geometry.size.width <= 540 ? max(0, 12 - geometry.safeAreaInsets.bottom) : 0)
                    .accessibilityIdentifier("lesson.player")
            }
            .accessibilityHidden(panels.active != nil)
            .overlayPreferenceValue(LessonLookupAnchorKey.self) { anchors in
                if let lesson = model.lesson, let panel = panels.active {
                    overlay(panel, lesson: lesson, geometry: geometry, anchors: anchors)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = toast {
                    Text(toast).designFont(16 * 0.84, relativeTo: .footnote)
                        .padding(.vertical, 10).padding(.horizontal, 16)
                        .foregroundStyle(palette.background.color)
                        .background(palette.textPrimary.color, in: RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: geometry.size.width * 0.86)
                        .padding(.bottom, max(0, 164 - geometry.safeAreaInsets.bottom))
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("lesson.toast")
                }
            }
        }
        .appPageCanvas()
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .toolbar(.hidden, for: .navigationBar)
        // 彻底移除原先 3 个同级 `.navigationDestination(isPresented:)`：
        // 生产环境一律通过 `pushLessonReaderDestination` 压入外层 `NavigationStack(path:)`；
        // 仅在孤立预览或单测未注入外层路径时，回落到单一枚举驱动的 `.fullScreenCover`。
        .fullScreenCover(item: $fallbackDestination) { destination in
            NavigationStack {
                LessonReaderDestinationView(destination: destination, service: service)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarLeading) {
                            Button("关闭") { fallbackDestination = nil }
                        }
                    }
            }
        }
        .task(id: toastID) {
            guard toast != nil else { return }
            do { try await Task.sleep(nanoseconds: 2_400_000_000) } catch { return }
            toast = nil
        }
        .onAppear {
            isPushingDestination = false
            if !didApplyReadingDefaults {
                didApplyReadingDefaults = true
                // 首次进入本课时同步账号默认的朗读倍速与单句循环偏好，课文内仍可自由切换三态循环。
                model.audio.setRate(preferences.readingSpeed)
                if preferences.repeatSentence {
                    model.audio.setLoopMode(.sentence)
                }
            }
            Task { await model.activate(autoNext: preferences.autoNext) }
        }
        // TTS 能力按需触发：仅在确认本课无原音频（media == nil）后才查询 /api/v1/tts/status，
        // 有原音频的课文直接跳过，减少入页无效网络请求。
        .task(id: model.shouldRefreshTTSCapability) {
            await model.refreshTTSCapabilityIfNeeded()
        }
        // 低优先级能力接口错峰刷新：等课文正文与媒体探测启动/完成后再异步刷新，
        // 并由 LessonsService 的会话缓存复用 5 分钟内的可用结果，不与音频首包争抢连接池。
        .task(id: model.isReadyForSecondaryCapabilities) {
            guard model.isReadyForSecondaryCapabilities else { return }
            async let speakingCheck: Void = model.speaking.refreshCapability()
            async let examplesCheck: Void = model.examples.refreshCapability()
            _ = await (speakingCheck, examplesCheck)
        }
        .onDisappear {
            closePanel()
            model.deactivate()
            toast = nil
        }
        .onChange(of: model.lesson?.version) { _ in closePanel() }
        .onChange(of: preferences.lessonLanguage) { _ in closePanel() }
        .onChange(of: preferences.autoNext) { _ in model.suspend() }
        .onChange(of: preferences.readingSpeed) { speed in
            model.audio.setRate(speed)
        }
        .onChange(of: preferences.repeatSentence) { enabled in
            model.setLoopMode(enabled ? .sentence : .off, autoNext: preferences.autoNext)
        }
        .onChange(of: blindMode) { blind in
            if blind { closePanel() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                model.suspend()
                if panels.active == .practice { closePanel() }
            } else if phase == .inactive {
                // 麦克风权限弹窗会短暂进入 inactive；只在等待授权时保留请求。
                model.suspend(preservingPermissionRequest: true)
            }
        }
    }

    private func notify(_ message: String) {
        toast = message
        toastID = UUID()
    }

    private func loopChanged(_ mode: LessonLoopMode) {
        switch mode {
        case .off: notify("已恢复顺序播放")
        case .sentence: notify("单句循环已开启")
        case .lesson: notify("整篇循环已开启")
        }
    }

    private func closePanel() {
        panels.close(model: model)
        lookupViewport.restore()
    }

    @ViewBuilder
    private func overlay(_ panel: LessonReaderPanel, lesson: LessonDetail, geometry: GeometryProxy,
                         anchors: [Int: Anchor<CGRect>]) -> some View {
        let selection = panels.lookup
        let rect = selection.flatMap { anchors[$0.sentenceIndex] }.map { geometry[$0] } ?? .zero
        LessonPanelFrame(title: panels.title, selectionRect: rect, close: closePanel,
                         reveal: { card in
            if !rect.isEmpty { lookupViewport.reveal(selection: rect, above: card) }
        }) {
            switch panel {
            case .practice:
                if let index = panels.index, lesson.sentences.indices.contains(index) {
                    LessonPracticeContent(model: model, panels: panels, lesson: lesson, index: index,
                                          service: service, language: preferences.lessonLanguage,
                                          dictate: { openDictation(index: index) })
                }
            case .lookup(let selected):
                if lesson.sentences.indices.contains(selected.sentenceIndex) {
                    LessonLookupCard(selection: selected, lesson: lesson, service: service,
                                     accent: preferences.pronunciationAccent, notify: notify,
                                     onWord: { id, source in
                        closePanel()
                        navigateReader(to: .wordDetail(wordID: id, source: source))
                    }, onExplain: { source in
                        closePanel()
                        panels.practice(source.sentenceIndex, model: model, initial: .explanation)
                    })
                }
            case .sentences, .speed, .options:
                LessonReaderOptions(model: model, audio: model.audio, preferences: preferences,
                                    comfortable: $comfortable, panels: panels, lesson: lesson,
                                    loopChanged: loopChanged, settings: {
                    closePanel()
                    navigateReader(to: .settings)
                }, entryBlindMode: blindBinding)
            }
        }
    }

    private var lessonContent: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let lesson = model.lesson {
                            if let message = model.completionErrorMessage {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(message).foregroundStyle(palette.error.color)
                                        .accessibilityIdentifier("lesson.completionError")
                                    Button("刷新课文") { Task { await model.retry() } }
                                        .disabled(model.isLoading || model.isSavingCompletion)
                                }
                            }
                            if blindMode {
                                blindNotice(lesson: lesson, viewportHeight: viewport.size.height)
                            } else {
                                visibleLesson(lesson)
                            }
                        }
                        if model.lesson == nil {
                            if model.isLoading {
                                AppStateView.loading(message: "正在读取课文…")
                            } else if let message = model.errorMessage {
                                AppStateView.error(
                                    title: "暂时无法加载课文",
                                    message: message,
                                    actionTitle: "重试加载",
                                    isRetrying: model.isLoading
                                ) {
                                    Task { await model.retry() }
                                }
                            }
                        } else {
                            if model.isLoading { ProgressView("正在读取课文…") }
                            if let message = model.errorMessage {
                                Text(message).foregroundStyle(palette.error.color)
                                Button("重试加载") { Task { await model.retry() } }
                            }
                        }
                        audioNotices
                    }
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LessonLookupScrollProbe(viewport: lookupViewport))
                }
                .onPreferenceChange(LessonCurrentHeightKey.self) { height in
                    guard height > 0, height != currentHeight else { return }
                    currentHeight = height
                    center(proxy, available: viewport.size.height, height: height)
                }
                .onChange(of: viewport.size) { size in center(proxy, available: size.height) }
                .onChange(of: model.lesson?.id) { _ in center(proxy, available: viewport.size.height) }
                .onChange(of: model.currentSentenceIndex) { _ in center(proxy, available: viewport.size.height) }
                .onChange(of: model.isActive) { _ in center(proxy, available: viewport.size.height) }
                .onReceive(model.audio.$isPlaying.removeDuplicates()) { playing in
                    if playing { center(proxy, available: viewport.size.height) }
                }
                .onChange(of: preferences.lessonLanguage) { _ in center(proxy, available: viewport.size.height) }
                .onChange(of: blindMode) { _ in center(proxy, available: viewport.size.height) }
                .onChange(of: preferences.largeText) { _ in center(proxy, available: viewport.size.height) }
                .onChange(of: comfortable) { _ in center(proxy, available: viewport.size.height) }
                .onChange(of: typeSize) { _ in center(proxy, available: viewport.size.height) }
            }
        }
    }

    private func center(_ proxy: ScrollViewProxy, available: CGFloat, height: CGFloat? = nil) {
        guard model.isActive, !blindMode, panels.lookup == nil,
              model.lesson?.sentences.indices.contains(model.currentSentenceIndex) == true else { return }
        proxy.scrollTo(model.currentSentenceIndex, anchor: (height ?? currentHeight) > available ? .top : .center)
    }

    /// 盲听主卡片：在顶栏与底部播放器之间的可视区垂直居中，消除下半屏死白；
    /// 同时展示当前课文标题、课程名与当前句进度，让盲听态既不剧透正文又能感知听读位置。
    private func blindNotice(lesson: LessonDetail, viewportHeight: CGFloat) -> some View {
        let totalSentences = max(1, lesson.sentences.count)
        let currentSentence = min(totalSentences, max(1, model.currentSentenceIndex + 1))
        let progressFraction = Double(currentSentence) / Double(totalSentences)

        return VStack(spacing: 0) {
            VStack(spacing: Tokens.Spacing.sm) {
                // 沿用原型 60×60 浅蓝圆角耳机图标块，与 AppStateView.empty 视觉语言保持统一。
                Image(systemName: "headphones")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(palette.accentText.color)
                    .frame(width: 60, height: 60)
                    .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .accessibilityHidden(true)

                VStack(spacing: Tokens.Spacing.xxs) {
                    Text("盲听中")
                        .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
                        .foregroundStyle(palette.textPrimary.color)
                        .multilineTextAlignment(.center)

                    Text(lesson.title)
                        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                        .foregroundStyle(palette.textPrimary.color)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("lesson.blindNotice.title")

                    if !courseTitle.isEmpty {
                        Text(courseTitle)
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // 盲听句序进度胶囊 + 细进度条：数据源均来自 LessonModel，随播放切句实时更新。
                VStack(spacing: Tokens.Spacing.xs) {
                    Text("第 \(currentSentence) / \(totalSentences) 句")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
                        .monospacedDigit()
                        .foregroundStyle(palette.accentText.color)
                        .padding(.horizontal, Tokens.Spacing.sm)
                        .padding(.vertical, 5)
                        .background(palette.surfaceBlue.color, in: Capsule())
                        .accessibilityIdentifier("lesson.blindNotice.progress")

                    GeometryReader { bounds in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(palette.surfaceBlue.color)
                            Capsule()
                                .fill(palette.primaryFill.color)
                                .frame(width: max(0, bounds.size.width * progressFraction))
                        }
                    }
                    .frame(maxWidth: 200, minHeight: 6, maxHeight: 6)
                    .accessibilityHidden(true)
                }
                .padding(.vertical, Tokens.Spacing.xxs)

                Text("暂停后可以重复播放当前句，或退出盲听查看原文。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button("显示原文") {
                    blindBinding.wrappedValue = false
                }
                .buttonStyle(.appSecondary)
                .padding(.top, Tokens.Spacing.xxs)
                .accessibilityIdentifier("lesson.blindNotice.showText")
            }
            .frame(maxWidth: .infinity, minHeight: 230)
            .padding(Tokens.Spacing.lg)
            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous))
            // 挂在卡片本身，方便布局回归测试直接校验盲听主卡在可视区内的垂直居中位置。
            .uiLayoutMeasured("lesson.blindNotice")
        }
        // 外层 VStack 顶部 8pt + 底部 14pt = 22pt，此处用 viewportHeight - 22 撑满可视视口并将卡片垂直居中；
        // 辅助大字号下内容若超出视口高度，ScrollView 仍可自然纵向滚动，不会裁切文案或按钮。
        .frame(maxWidth: .infinity, minHeight: max(230, viewportHeight - 22), alignment: .center)
    }

    @ViewBuilder
    private func visibleLesson(_ lesson: LessonDetail) -> some View {
        if model.isOfflineSnapshot {
            // 断网回落至本机缓存正文时展示轻量提示，明确告知当前为离线缓存读听模式。
            HStack(spacing: Tokens.Spacing.xs) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.accentText.color)
                    .accessibilityHidden(true)
                Text("离线模式 · 正在阅读本机缓存，联网后可同步最新内容与进度")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tokens.Spacing.sm)
            .padding(.vertical, Tokens.Spacing.xs)
            .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            .padding(.bottom, Tokens.Spacing.sm)
            .accessibilityIdentifier("lesson.offlineNotice")
        }
        LessonHeaderFlowLayout {
            if let position = navigation.lessons.firstIndex(where: { $0.id == lesson.id }) {
                Text(courseTitle.isEmpty ? "第 \(position + 1) 课" : "第 \(position + 1) 课 · \(courseTitle)")
            } else if !courseTitle.isEmpty { Text(courseTitle) }
            Text("点词查义 · ✦ 练习")
        }
        .font(.footnote).padding(.horizontal, 8).padding(.bottom, 14)
        if lesson.sentences.isEmpty { Text("暂无课文内容。") }
        LessonSentenceList(model: model, preferences: preferences, lesson: lesson, comfortable: comfortable,
                           lookupSelection: panels.lookup, onLookup: { panels.lookUp($0, model: model) },
                           onPractice: { panels.practice($0, model: model) }, closeLookup: closePanel)
        LessonGrammarPointsView(lessonId: lesson.id, service: service)
        if let notice = model.speaking.capabilityMessage {
            Text(notice).foregroundStyle(palette.textPrimary.color)
            Button("重试跟读服务") { Task { await model.speaking.refreshCapability() } }
                .disabled(model.speaking.isChecking)
        }
        ExamplesCapabilityView(model: model.examples)
    }

    private func openDictation(index: Int? = nil) {
        guard let lesson = model.lesson, !isPushingDestination else { return }
        // 记录脱敏面包屑，便于主线程挂死看门狗还原现场（不含任何课文 ID 或正文）。
        CrashLogStore.shared.recordBreadcrumb("lesson:dictation.open")
        closePanel()
        // 统一从登录会话隔离的 DictationSessionStore 准备或复用 DictationModel，确保返回课文再进入仍保留草稿。
        let dictation = service.prepareDictationModel(
            lesson: lesson,
            explicitSentenceIndex: index,
            currentSentenceIndex: model.currentSentenceIndex
        )
        // 先完成轻量状态暂停（音频会话停用与 TTS 释放已全部异步化，不阻塞主线程），再通过值类型路径压入听写页。
        model.suspend()
        navigateReader(
            to: .dictation(
                lessonId: lesson.id,
                version: lesson.version,
                initialSentenceIndex: dictation.sentenceIndex
            )
        )
    }

    /// 统一的阅读页二级导航分发：优先压入外层 `NavigationStack(path:)`，孤立挂载时回落单一 `fullScreenCover`。
    private func navigateReader(to destination: LessonReaderDestination) {
        guard !isPushingDestination else { return }
        CrashLogStore.shared.recordBreadcrumb(destination.breadcrumbName)
        if let push = pushLessonReaderDestination {
            isPushingDestination = true
            push(destination)
        } else {
            fallbackDestination = destination
        }
    }

    // 下载错误、无原音频、无时间轴分别有自己的恢复路径。提示随正文滚动，
    // 不让错误文案挤走播放器，也不在查询失败时误开 TTS。
    private var audioNotices: some View {
        VStack(alignment: .leading, spacing: 8) {
            LessonAudioNotice(model: model, audio: model.audio, autoNext: preferences.autoNext)
            if !model.isLoading && !model.isLoadingAudio,
               model.media == nil, model.audioErrorMessage == nil, model.lesson != nil {
                missingAudio
            }
            if let message = model.audioErrorMessage {
                Text(message).foregroundStyle(palette.error.color)
                Button("重试加载音频") { model.retryAudio() }.disabled(model.isLoadingAudio)
            }
            if let message = navigation.errorMessage {
                Text(message).foregroundStyle(palette.error.color)
                Button("重试课程目录") { Task { await navigation.load() } }.disabled(navigation.isLoading)
            }
        }
        .font(.footnote)
    }

    private var missingAudio: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Text("暂无音频，可整篇朗读")
                .accessibilityIdentifier("lesson.player.noAudio")
            Button {
                if model.reading.isReading { model.reading.stop() }
                else { model.readSentence(model.currentSentenceIndex, lookAhead: preferences.lookAhead,
                                   autoNext: preferences.autoNext) }
            } label: {
                Label(model.reading.isReading ? "停止朗读" : (preferences.autoNext ? "从当前句连续朗读" : "朗读当前句"),
                      systemImage: model.reading.isReading ? "stop.fill" : "speaker.wave.2")
            }
            .buttonStyle(.appSecondary)
            .disabled(!model.reading.isReading && (!model.reading.configured || model.lesson?.sentences.isEmpty == true))
            .accessibilityIdentifier("lesson.readAll")
            // 定案 C：这里只提示用户去 Web，iOS 不提供文件选择器或上传请求。
            Text("如需原音频，请前往 Web 端上传本课音频。")
                .accessibilityIdentifier("lesson.player.webUploadHint")
            if model.reading.isChecking { ProgressView("检查朗读服务…") }
            if let notice = model.reading.notice {
                Text(notice)
                Button("重试朗读服务") { Task { await model.reading.refreshCapability() } }
                    .disabled(model.reading.isChecking)
            }
        }
        .frame(maxWidth: .infinity)
        .speakerCard()
    }
}

/// 播放器的错误和循环状态由音频子对象发布，直接观察它才能在切换循环后更新提示。
@MainActor
private struct LessonAudioNotice: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var audio: LessonAudioPlayer
    let autoNext: Bool

    var body: some View {
        if model.media != nil, model.sentenceLoopUnavailable {
            // 该计算属性已判断是否选择单句循环；缺时间轴时解释暂停原因和继续方法。
            Text("当前句没有有效时间轴，单句循环已暂停；请选择有时间轴的句子继续。")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        } else if model.media != nil, audio.loopMode != .sentence, !autoNext,
                  model.lesson?.sentences.contains(where: { !$0.hasTiming }) == true {
            // 不循环与整篇循环都遵守自动下一句偏好；逐句停止时同样需要可靠时间轴。
            Text("部分句子没有时间轴，无法逐句播放原音频；请开启自动下一句播放整段。")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        }
        if let message = audio.errorMessage {
            Text(message)
            Button("重试加载音频") { model.retryAudio() }
                .disabled(model.isLoadingAudio)
        }
    }
}

/// 当前行可能比整个滚动区还高。子视图只报告当前句高度，父视图据此选择顶部或居中。
struct LessonCurrentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

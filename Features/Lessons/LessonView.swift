import SwiftUI

@MainActor
struct LessonView: View {
    @StateObject private var navigation: LessonNavigationModel
    let courseTitle: String
    private let service: LessonsService

    init(lessonId: String, courseId: String, courseTitle: String, service: LessonsService) {
        self.courseTitle = courseTitle
        self.service = service
        _navigation = StateObject(wrappedValue: LessonNavigationModel(
            lessonId: lessonId, courseId: courseId, service: service
        ))
    }

    var body: some View {
        // 用课文 ID 重建内页，让播放器、跟读目标和滚动位置各自归属当前课文。
        // 外层仍是目录打开的同一个导航层，连续切课不会堆出很多返回页面。
        LessonPage(lessonId: navigation.lessonId, courseTitle: courseTitle,
                   service: service, navigation: navigation)
            .id(navigation.lessonId)
            // 请求根布局移除自定义底栏及占位；从任一目录、首页或历史入口进入都生效。
            .modifier(LessonHidesRootTabBar())
            // 与课程目录一样允许读取跨短暂切 Tab 完成，避免取消旧请求与重入互相卡住。
            .onAppear { Task { await navigation.load() } }
    }
}

@MainActor
private struct LessonPage: View {
    @StateObject private var model: LessonModel
    @ObservedObject var navigation: LessonNavigationModel
    @EnvironmentObject private var session: AuthSession
    let courseTitle: String
    // 将已有的会话服务传给听写入口，避免额外创建未绑定登录会话的客户端。
    private let service: LessonsService

    init(lessonId: String, courseTitle: String, service: LessonsService, navigation: LessonNavigationModel) {
        self.courseTitle = courseTitle
        self.service = service
        self.navigation = navigation
        _model = StateObject(wrappedValue: LessonModel(lessonId: lessonId, service: service))
    }

    var body: some View {
        // AuthSession 的子对象变化不会自动向父对象转发；阅读内容必须直接观察同一偏好对象。
        LessonReaderContent(model: model, preferences: session.readingPreferences,
                            navigation: navigation, courseTitle: courseTitle, service: service)
    }
}

@MainActor
private struct LessonReaderContent: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    @ObservedObject var navigation: LessonNavigationModel
    // 听写模型由课文页持有，返回正文再进入时保留待确认提交和原幂等键。
    @State private var sentenceDictation: DictationModel?
    @State private var showsSentenceDictation = false
    // 释义卡属于阅读页覆盖层，正文和底部播放器的实际高度不随卡片出现而变化。
    @State private var lookupSelection: LessonLookupSelection?
    @StateObject private var lookupViewport = LessonLookupViewport()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let courseTitle: String
    let service: LessonsService

    var body: some View {
        // 阅读页隐藏根底栏后，正文与播放器共享整个导航内容区。
        // VStack 让正文和播放器各占一块实际高度；错误提示变高时，滚动区会自动缩短，
        // 而不是被播放器盖住。正文自身的 padding 继续为最后一句保留底部阅读间距。
        VStack(spacing: 0) {
            lessonContent
            audioArea
                // 播放器外侧改用 8pt 留白，为同排七个按钮保留宽度；正文仍沿用原来的阅读边距。
                .padding(.horizontal, Tokens.Spacing.xs)
                .background(Tokens.Colors.background)
        }
        .overlayPreferenceValue(LessonLookupAnchorKey.self) { anchors in
            lookupOverlay(anchors: anchors)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("课文")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showsSentenceDictation) {
            if let dictation = sentenceDictation {
                DictationView(model: dictation, service: service)
                    .task { await dictation.loadSummary() }
            }
        }
        // 读取可跨短暂的 Tab 切换完成；模型的 isActive 决定是否落地，避免取消/重入之间丢掉加载。
        .onAppear { Task { await model.activate(autoNext: preferences.autoNext) } }
        // 能力查询与课文加载互不阻塞；离页时 SwiftUI 取消此请求，不影响阅读进度保存。
        .task { await model.reading.refreshCapability() }
        .task { await model.speaking.refreshCapability() }
        .task { await model.examples.refreshCapability() }
        .onDisappear {
            lookupSelection = nil
            lookupViewport.restore()
            model.deactivate()
        }
        .onChange(of: lookupSelection) { selection in
            if selection == nil { lookupViewport.restore() }
        }
        .onChange(of: preferences.lessonLanguage) { _ in lookupSelection = nil }
        .onChange(of: preferences.autoNext) { _ in
            // 当前队列已经按旧偏好准备音频，先停止；下次播放使用新偏好，避免意外多播一句。
            model.suspend()
        }
        .onChange(of: preferences.blindMode) { blind in
            // 跟读面板持有原句和录音草稿，进入盲听时收好草稿；原音频及课文 TTS 继续播放。
            if blind {
                lookupSelection = nil
                model.speaking.close()
                model.examples.close()
                // 盲听不能继续展示或生成带原句内容的讲解，旧流也必须立即取消。
                model.explanation.close()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                model.suspend()
                // 真正进入后台才取消讲解；临时系统弹窗不应丢掉正在等待的首段内容。
                model.explanation.close()
            } else if phase == .inactive { model.suspend(preservingPermissionRequest: true) }
        }
    }

    // 只把可滚动的正文单独命名，原来的句子定位、加载和播放触发行为保持不变。
    private var lessonContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // 工具行与正文只留 4pt；空的错误/能力区块不再累加 16pt 的段落间距。
                LazyVStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    if let lesson = model.lesson {
                        // 标题与完成胶囊共用一行，语言、听写及四个偏好共用横向工具行。
                        // 听写沿用本页已有模型，返回正文后仍能恢复待确认提交。
                        LessonHeaderView(model: model, preferences: preferences, lesson: lesson,
                                         courseTitle: courseTitle) {
                            openDictation(lesson: lesson)
                        }
                        completionError
                        if preferences.blindMode {
                            // 从视图树移除图文及会泄露原句的跟读/例句入口，VoiceOver 也不会读出隐藏内容。
                            Label("盲听中，课文图文已隐藏", systemImage: "ear")
                                .accessibilityIdentifier("lesson.blindNotice")
                        } else {
                            visibleLesson(lesson)
                        }
                    }
                    if model.isLoading { ProgressView("正在读取课文…") }
                    if let message = model.errorMessage {
                        Text(message)
                        Button("重试加载") { Task { await model.retry() } }
                    }
                }
                .padding(.horizontal, Tokens.Spacing.lg)
                .padding(.top, Tokens.Spacing.xs)
                .padding(.bottom, Tokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LessonLookupScrollProbe(viewport: lookupViewport))
            }
            // 正文插入后再定位恢复的句子；不依赖索引变化（恢复到第 0 句时值可能没有变化）。
            .onChange(of: model.lesson?.id) { _ in
                proxy.scrollTo(model.currentSentenceIndex, anchor: .center)
            }
            .onChange(of: model.highlightedSentenceIndex) { index in
                // 音频可以继续切句，但查词时不追随播放滚动，防止手柄从手指下移走。
                guard let index = index, lookupSelection == nil else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    proxy.scrollTo(index, anchor: .center)
                }
            }
            .onChange(of: model.isActive) { active in
                if active { proxy.scrollTo(model.currentSentenceIndex, anchor: .center) }
            }
        }
    }

    /// 整块图文只在非盲听时构建，既减少视图嵌套，也保证辅助功能树不残留隐藏原句。
    @ViewBuilder
    private func visibleLesson(_ lesson: LessonDetail) -> some View {
        // 关联语法与能力说明放在句子列表之后，工具行下面直接开始读第一句。
        // 它们仍属于非盲听区域，隐藏全文时不会通过这些说明泄露原句。
        // 听写入口已移到头部工具行；统计继续在现有听写页展示，正文不再重复占一块空间。
        if lesson.sentences.isEmpty {
            Text("暂无课文内容。")
        }
        // 紧凑列表单独观察阅读偏好；句子仍使用原始零基索引，供播放和滚动定位复用。
        // 大字号只提高 Dynamic Type 下限，紧凑行内的 ScaledMetric 随环境缩放。
        // 选区共享给覆盖层，例句和详解继续使用列表的大半屏；所有入口沿用当前账号服务。
        LessonSentenceList(model: model, preferences: preferences, lesson: lesson, service: service,
                           openDictation: { index in openDictation(lesson: lesson, index: index) },
                           lookupSelection: $lookupSelection)
        .modifier(LessonReadingTextSize(largeText: preferences.largeText))
        LessonGrammarPointsView(lessonId: lesson.id, service: service)
        if let notice = model.speaking.capabilityMessage {
            // 入口禁用时仍说明原因，并保留能力查询的重试操作，不占据首句上方空间。
            Text(notice).foregroundStyle(Tokens.Colors.textTertiary)
            Button("重试跟读服务") { Task { await model.speaking.refreshCapability() } }
                .disabled(model.speaking.isChecking)
        }
        ExamplesCapabilityView(model: model.examples)
    }

    /// 覆盖层使用偶奇填充挖出当前正文的触摸区域：卡外点按只关闭，手柄仍能拖动。
    /// 卡片有固定的可用高度和内部滚动，大字号不会把正文推出屏幕。
    @ViewBuilder
    private func lookupOverlay(anchors: [Int: Anchor<CGRect>]) -> some View {
        if let selection = lookupSelection, let lesson = model.lesson,
           lesson.sentences.indices.contains(selection.sentenceIndex) {
            GeometryReader { geometry in
                let sentence = lesson.sentences[selection.sentenceIndex]
                let rect = anchors[selection.sentenceIndex].map { geometry[$0] } ?? .zero
                let height = min(360.0, max(200.0, geometry.size.height * 0.48))
                let cardRect = CGRect(x: 0, y: geometry.size.height - height,
                                      width: geometry.size.width, height: height)
                ZStack(alignment: .bottom) {
                    Color.clear
                        .contentShape(LessonLookupDismissShape(selectionRect: rect), eoFill: true)
                        .onTapGesture { lookupSelection = nil }
                        .accessibilityLabel("关闭释义卡")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("lesson.lookup.dismissOutside")
                    LessonLookupCard(query: selection.query, isSentence: selection.isSentence(in: sentence.text),
                                     translation: sentence.translation,
                                     source: DictionaryLessonSource(lessonId: lesson.id, contentVersion: lesson.version,
                                                                    sentenceIndex: selection.sentenceIndex),
                                     service: service.dictionaryService,
                                     onClose: { lookupSelection = nil },
                                     onExplain: { source in
                        // 复用 main 新合入的详解大半屏，只设置固定句子目标，不再创建第二个 sheet。
                        // 先收起其他句子面板，避免两个弹层争抢呈现；原文播放不受影响。
                        model.examples.close()
                        model.speaking.close()
                        model.explanation.open(LessonExplanationTarget(lesson: lesson, index: source.sentenceIndex))
                    })
                    .frame(height: height)
                    .background(Tokens.Colors.card)
                    .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
                    .accessibilityIdentifier("lesson.lookup.card")
                }
                .onAppear { lookupViewport.reveal(selection: rect, above: cardRect) }
                .onChange(of: rect) { value in lookupViewport.reveal(selection: value, above: cardRect) }
            }
        }
    }

    @ViewBuilder
    private var completionError: some View {
        // 正常状态不构建额外容器；保存失败时保留原来的错误说明和刷新课文入口。
        if let message = model.completionErrorMessage {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                    .accessibilityIdentifier("lesson.completionError")
                Button("刷新课文") { Task { await model.retry() } }
                    .disabled(model.isLoading || model.isSavingCompletion)
            }
        }
    }

    private func openDictation(lesson: LessonDetail, index: Int? = nil) {
        // 同一版本复用模型；若有待确认提交，selectSentence 会遵守 canSelect，
        // 先回到那道待重试的题目，不为另一句生成新的提交编号。
        if sentenceDictation?.lesson.version != lesson.version {
            sentenceDictation = DictationModel(lesson: lesson, service: service.dictationService)
        }
        // 头部入口不重新选题，保留原有答案草稿和结果；句级入口才明确切到指定索引。
        if let index = index { sentenceDictation?.selectSentence(index) }
        model.suspend()
        showsSentenceDictation = true
    }

    @ViewBuilder
    private var audioArea: some View {
        // 蓝卡始终存在：无媒体或尚未就绪时，禁用原音频操作，仍可用底栏切换课文和句子。
        // 加载状态只出现在蓝卡标题旁；错误和缺媒体说明仍保留可操作的重试入口。
        VStack(spacing: Tokens.Spacing.xs) {
            if preferences.blindMode, let lesson = model.lesson, !lesson.sentences.isEmpty {
                // 底栏已有上一句/下一句，这里只报句数，不重复按钮，也不泄露盲听原句。
                Text("第 \(model.currentSentenceIndex + 1) / \(lesson.sentences.count) 句")
            }
            LessonPlayerControls(model: model, navigation: navigation, audio: model.audio,
                                 lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
            // 加载中不插入额外一行，避免下载开始/结束时把播放器与正文一起顶动。
            if !model.isLoading && !model.isLoadingAudio,
               model.media == nil, model.audioErrorMessage == nil, model.lesson != nil {
                missingAudio
            }
            if let message = model.audioErrorMessage {
                Text(message)
                Button("重试加载音频") { model.retryAudio() }
                    .disabled(model.isLoadingAudio)
            }
            // 目录失败只影响切课，重试入口留在卡片下方，不占用七个按钮的同排空间。
            if let message = navigation.errorMessage {
                Text(message)
                Button("重试课程目录") { Task { await navigation.load() } }
                    .disabled(navigation.isLoading)
            }
        }
        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
        .tracking(Tokens.Typography.bodyTextSmall.letterSpacing)
        .padding(.vertical, Tokens.Spacing.xxs)
        .accessibilityIdentifier("lesson.player")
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

/// 蓝卡把标题、进度、七个控制按钮各放一行，提示信息则留在卡片下方。
/// 直接观察 audio：播放时间和循环模式属于子对象，不能只依赖 model 的更新通知。
@MainActor
struct LessonPlayerControls: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var navigation: LessonNavigationModel
    @ObservedObject var audio: LessonAudioPlayer
    let lookAhead: Bool
    let autoNext: Bool
    // 拖动期间使用独立草稿，防止播放进度更新把手指正在选择的位置拉回原处。
    @State private var isDragging = false
    @State private var draftPosition = 0.0

    var body: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            VStack(spacing: 0) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(model.lesson?.title ?? "课文音频")
                        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .semibold)
                        // 长标题只在视觉上尾部省略；VoiceOver 仍能朗读完整的课文标题。
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // 固定小格只改变内容、不改变行高；包括下载结束后 AVPlayer 准备媒体的短暂阶段。
                    // 无可见文字提示，但 VoiceOver 仍能获知加载状态。
                    ZStack {
                        if model.isLoading || model.isLoadingAudio || (model.media != nil && !audio.isReady && audio.errorMessage == nil && model.audioErrorMessage == nil) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(Tokens.Colors.onPrimary)
                                .accessibilityLabel("音频加载中")
                                .accessibilityIdentifier("lesson.player.loading")
                        }
                    }
                    .frame(width: 16, height: 16)
                }
                progressRow
                LessonTransportControls(model: model, navigation: navigation,
                                        lookAhead: lookAhead, autoNext: autoNext)
                    // 在蓝色播放器内叠加深色半透明底，白色图标在明暗主题中都保持清楚。
                    .background(Tokens.Colors.playerControlsBackdrop,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Tokens.Colors.onPrimary)
            .tint(Tokens.Colors.onPrimary)
            // 横向内外各 8pt，保留七键的弹性宽度；纵向只留 4pt，按钮仍保持 44pt 点击高度。
            // 不用压缩触摸区域换取紧凑外观，较大的辅助字号仍可按内容自然增高。
            .padding(.horizontal, Tokens.Spacing.xs)
            .padding(.vertical, Tokens.Spacing.xxs)
            .background(Tokens.Colors.primary, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))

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

    private var progressRow: some View {
        // 时间与滑块共用一行；时间允许缩小以适应大字号或超长音频，滑块使用剩余宽度。
        HStack(spacing: Tokens.Spacing.xxs) {
            Text(LessonTimeline.timeText(milliseconds: isDragging ? Int(draftPosition) : audio.positionMs))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .layoutPriority(1)
            Slider(
                value: Binding(
                    get: { isDragging ? draftPosition : Double(audio.positionMs) },
                    set: { value in
                        draftPosition = value
                        // VoiceOver 调整可能不触发触摸编辑回调，也必须把新位置交给页面模型。
                        if !isDragging { model.seek(to: Int(value), autoNext: autoNext) }
                    }
                ),
                in: 0...Double(max(1, audio.durationMs)),
                onEditingChanged: { editing in
                    if editing {
                        draftPosition = Double(audio.positionMs)
                        isDragging = true
                    } else {
                        isDragging = false
                        model.seek(to: Int(draftPosition), autoNext: autoNext)
                    }
                }
            )
            .frame(minWidth: 0, maxWidth: .infinity)
            .disabled(model.media == nil || !audio.isReady)
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(LessonTimeline.timeText(milliseconds: audio.positionMs))，共 \(LessonTimeline.timeText(milliseconds: audio.durationMs))")
            .accessibilityIdentifier("lesson.player.progress")
            Text(LessonTimeline.timeText(milliseconds: audio.durationMs))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .layoutPriority(1)
        }
        .monospacedDigit()
        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption)
        .tracking(Tokens.Typography.labelSmall.letterSpacing)
    }
}

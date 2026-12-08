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
            // 与课程目录一样允许读取跨短暂切 Tab 完成，避免取消旧请求与重入互相卡住。
            .onAppear { Task { await navigation.load() } }
    }
}

@MainActor
private struct LessonPage: View {
    @StateObject private var model: LessonModel
    @ObservedObject var navigation: LessonNavigationModel
    // 听写模型由课文页持有，返回正文再进入时保留待确认提交和原幂等键。
    @State private var sentenceDictation: DictationModel?
    @State private var showsSentenceDictation = false
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        // 根视图已经用 safeAreaInset 放置胶囊 TabBar，这里不能再嵌套底部插入区。
        // VStack 让正文和播放器各占一块实际高度；播放器变高时，滚动区会自动缩短，
        // 而不是被播放器盖住。正文自身的 padding 继续为最后一句保留底部阅读间距。
        VStack(spacing: 0) {
            lessonContent
            audioArea
                .padding(.horizontal, Tokens.Spacing.lg)
                .background(Tokens.Colors.background)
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
        .onAppear { Task { await model.activate() } }
        // 能力查询与课文加载互不阻塞；离页时 SwiftUI 取消此请求，不影响阅读进度保存。
        .task { await model.reading.refreshCapability() }
        .task { await model.speaking.refreshCapability() }
        .task { await model.examples.refreshCapability() }
        .onDisappear { model.deactivate() }
        .onChange(of: scenePhase) { phase in
            if phase == .background { model.suspend() }
            else if phase == .inactive { model.suspend(preservingPermissionRequest: true) }
        }
    }

    // 只把可滚动的正文单独命名，原来的句子定位、加载和播放触发行为保持不变。
    private var lessonContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    if let lesson = model.lesson {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(courseTitle).foregroundStyle(Tokens.Colors.textSecondary)
                            Text(lesson.title)
                                .designFont(Tokens.Typography.titleSize, relativeTo: .title, weight: .bold)
                            Text("版本 \(lesson.version)")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        }
                        .padding(.bottom, Tokens.Spacing.xs)
                        // 使用已加载的正文和版本进入听写；版本改变时重建状态，不能沿用旧版题目。
                        DictationEntryView(lesson: lesson, service: service)
                            .id("\(lesson.id)-\(lesson.version)")
                        if lesson.sentences.isEmpty {
                            Text("暂无课文内容。")
                        }
                        if let notice = model.speaking.capabilityMessage {
                            // 入口禁用时仍说明原因，并保留能力查询的重试操作。
                            Text(notice).foregroundStyle(Tokens.Colors.textSecondary)
                            Button("重试跟读服务") { Task { await model.speaking.refreshCapability() } }
                                .disabled(model.speaking.isChecking)
                        }
                        // 能力只在整页查询一次；不可用原因集中显示，每句的入口仍可见但置灰。
                        ExamplesCapabilityView(model: model.examples)
                        ForEach(Array(lesson.sentences.enumerated()), id: \.offset) { index, sentence in
                            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                                sentenceRow(sentence, index: index)
                                // 使用服务端正文的版本和原始零基索引，不根据显示行号加一。
                                ExamplesEntryView(
                                    model: model.examples,
                                    target: .sentence(lessonId: lesson.id, contentVersion: lesson.version, sentenceIndex: index),
                                    onWillOpen: { model.suspend() }, onWillRead: { model.suspend() }
                                )
                                .accessibilityIdentifier("lesson.examples.open.\(index)")
                                sentenceActions(lesson: lesson, index: index)
                                if let target = model.speaking.target,
                                   target.sentenceIndex == index, target.contentVersion == lesson.version {
                                    LessonSpeakingView(model: model.speaking, target: target)
                                }
                            }
                            .id(index)
                        }
                    }
                    if model.isLoading { ProgressView("正在读取课文…") }
                    if let message = model.errorMessage {
                        Text(message)
                        Button("重试加载") { Task { await model.retry() } }
                    }
                }
                .padding(Tokens.Spacing.lg)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // 正文插入后再定位恢复的句子；不依赖索引变化（恢复到第 0 句时值可能没有变化）。
            .onChange(of: model.lesson?.id) { _ in
                proxy.scrollTo(model.currentSentenceIndex, anchor: .center)
            }
            .onChange(of: model.highlightedSentenceIndex) { index in
                guard let index = index else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    proxy.scrollTo(index, anchor: .center)
                }
            }
            .onChange(of: model.isActive) { active in
                if active { proxy.scrollTo(model.currentSentenceIndex, anchor: .center) }
            }
        }
    }

    private func sentenceRow(_ sentence: LessonSentence, index: Int) -> some View {
        Button { model.selectSentence(index, lookAhead: session.readingPreferences.lookAhead) } label: {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text(sentence.text)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                if !sentence.translation.isEmpty {
                    Text(sentence.translation)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Tokens.Spacing.md)
            .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.card)
                    .stroke(model.highlightedSentenceIndex == index ? Tokens.Colors.primary : .clear, lineWidth: 2)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.highlightedSentenceIndex == index ? .isSelected : [])
        .accessibilityHint(model.media != nil && sentence.hasTiming ? "跳转到此句播放" :
            (model.media == nil && model.reading.configured && !model.isLoadingAudio && model.audioErrorMessage == nil ? "朗读此句并记录阅读位置" : "记录阅读位置"))
        // 不禁用正文的阅读定位；真正的朗读入口在下方独立呈现并按 configured 禁用。
        .contextMenu {
            if model.media == nil {
                Button {
                    model.readSentence(index, lookAhead: session.readingPreferences.lookAhead)
                } label: {
                    Label("朗读此句", systemImage: "speaker.wave.2")
                }
                .disabled(!model.reading.configured || model.isLoadingAudio || model.audioErrorMessage != nil)
            }
        }
    }

    private func sentenceActions(lesson: LessonDetail, index: Int) -> some View {
        // 操作独立于正文 Button；较窄屏幕或大字体可横向滚动，不压缩 44pt 触摸区域。
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Tokens.Spacing.md) {
                Button {
                    model.selectSentence(index, lookAhead: session.readingPreferences.lookAhead)
                } label: {
                    Label("听原句", systemImage: "speaker.wave.2")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .accessibilityLabel("听第 \(index + 1) 句原句")
                .accessibilityIdentifier("lesson.listen.\(index)")
                Button {
                    // 同一版本复用模型；若有待确认提交，selectSentence 会遵守 canSelect，
                    // 先回到那道待重试的题目，不为另一句生成新的提交编号。
                    if sentenceDictation?.lesson.version != lesson.version {
                        sentenceDictation = DictationModel(lesson: lesson, service: service.dictationService)
                    }
                    sentenceDictation?.selectSentence(index)
                    model.suspend()
                    showsSentenceDictation = true
                } label: {
                    Label("听写", systemImage: "headphones")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .disabled(index >= 200 || !(1...100).contains(lesson.version))
                .accessibilityLabel("听写第 \(index + 1) 句")
                .accessibilityIdentifier("lesson.dictation.open.\(index)")
                Button { model.openSpeaking(index) } label: {
                    Label("跟读", systemImage: "mic")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .disabled(model.speaking.capabilities?.transcriptionAvailable != true)
                .accessibilityLabel("跟读第 \(index + 1) 句")
                .accessibilityIdentifier("lesson.speaking.open.\(index)")
            }
        }
    }

    private var audioArea: some View {
        // 常驻容器不依赖 media：查询中、失败、无媒体时都有可见内容，且仍占据 VStack 的底部。
        // Player 的高度/圆角未实测，使用已有间距和圆角令牌，让内容与 Dynamic Type 决定高度。
        VStack(spacing: Tokens.Spacing.xs) {
            if model.media != nil {
                LessonPlayerControls(audio: model.audio, seek: model.seek, retry: model.retryAudio)
            } else if model.isLoading || model.isLoadingAudio {
                ProgressView("正在读取音频…")
            } else if model.audioErrorMessage == nil, model.lesson != nil {
                missingAudio
            } else if model.lesson == nil {
                Text("课文加载后可播放音频或整篇朗读。")
            }
            if model.media != nil, model.isLoadingAudio { ProgressView("正在读取音频…") }
            if let message = model.audioErrorMessage {
                Text(message)
                Button("重试加载音频") { model.retryAudio() }
                    .disabled(model.isLoadingAudio)
            }
            LessonTransportControls(model: model, navigation: navigation,
                                    lookAhead: session.readingPreferences.lookAhead)
        }
        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
        .tracking(Tokens.Typography.bodyTextSmall.letterSpacing)
        .padding(.vertical, Tokens.Spacing.xs)
        .accessibilityIdentifier("lesson.player")
    }

    private var missingAudio: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Text("暂无音频，可整篇朗读")
                .accessibilityIdentifier("lesson.player.noAudio")
            Button {
                if model.reading.isReading { model.reading.stop() }
                else { model.readAll(lookAhead: session.readingPreferences.lookAhead) }
            } label: {
                Label(model.reading.isReading ? "停止朗读" : "整篇朗读",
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

/// 拖动期间用独立草稿驱动滑块，播放 tick 不会把手指正在选择的位置拉回原处。
@MainActor
private struct LessonPlayerControls: View {
    @ObservedObject var audio: LessonAudioPlayer
    let seek: (Int) -> Void
    let retry: () -> Void
    @State private var isDragging = false
    @State private var draftPosition = 0.0

    var body: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            HStack(spacing: Tokens.Spacing.md) {
                Button { audio.togglePlayback() } label: {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                        .overlay {
                            RoundedRectangle(cornerRadius: Tokens.Radius.button)
                                .strokeBorder(Tokens.Colors.onPrimary, lineWidth: 1)
                        }
                }
                .disabled(!audio.isReady)
                .accessibilityLabel(audio.isPlaying ? "暂停" : "播放")
                .accessibilityIdentifier("lesson.player.playPause")
                Slider(
                    value: Binding(
                        get: { isDragging ? draftPosition : Double(audio.positionMs) },
                        set: { value in
                            draftPosition = value
                            // VoiceOver 调整可能不触发触摸编辑回调，同样需要真正定位音频。
                            if !isDragging { seek(Int(value)) }
                        }
                    ),
                    in: 0...Double(max(1, audio.durationMs)),
                    onEditingChanged: { editing in
                        if editing {
                            draftPosition = Double(audio.positionMs)
                            isDragging = true
                        } else {
                            isDragging = false
                            seek(Int(draftPosition))
                        }
                    }
                )
                .disabled(!audio.isReady)
                .accessibilityLabel("播放进度")
                .accessibilityValue("\(LessonTimeline.timeText(milliseconds: audio.positionMs))，共 \(LessonTimeline.timeText(milliseconds: audio.durationMs))")
                .accessibilityIdentifier("lesson.player.progress")
            }
            HStack {
                Text(LessonTimeline.timeText(milliseconds: isDragging ? Int(draftPosition) : audio.positionMs))
                Spacer()
                Text(LessonTimeline.timeText(milliseconds: audio.durationMs))
            }
            .monospacedDigit()
            .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption)
            .tracking(Tokens.Typography.labelSmall.letterSpacing)
            if let message = audio.errorMessage {
                Text(message)
                Button("重试加载音频", action: retry)
            }
        }
        // Speaker Audio Message 的蓝底、白色控件和带描边播放键；精确尺寸沿用现有令牌。
        .buttonStyle(.plain)
        .foregroundStyle(Tokens.Colors.onPrimary)
        .tint(Tokens.Colors.onPrimary)
        .padding(Tokens.Spacing.sm)
        .background(Tokens.Colors.primary, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }
}

import SwiftUI

@MainActor
struct LessonView: View {
    @StateObject private var model: LessonModel
    @EnvironmentObject private var session: AuthSession
    let courseTitle: String
    // 将已有的会话服务传给听写入口，避免额外创建未绑定登录会话的客户端。
    private let service: LessonsService

    init(lessonId: String, courseTitle: String, service: LessonsService) {
        self.courseTitle = courseTitle
        self.service = service
        _model = StateObject(wrappedValue: LessonModel(lessonId: lessonId, service: service))
    }

    var body: some View {
        // AuthSession 的子对象变化不会自动向父对象转发；阅读内容必须直接观察同一偏好对象。
        LessonReaderContent(model: model, preferences: session.readingPreferences,
                            courseTitle: courseTitle, service: service)
    }
}

@MainActor
private struct LessonReaderContent: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let courseTitle: String
    let service: LessonsService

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
        // 读取可跨短暂的 Tab 切换完成；模型的 isActive 决定是否落地，避免取消/重入之间丢掉加载。
        .onAppear { Task { await model.activate(autoNext: preferences.autoNext) } }
        // 能力查询与课文加载互不阻塞；离页时 SwiftUI 取消此请求，不影响阅读进度保存。
        .task { await model.reading.refreshCapability() }
        .task { await model.speaking.refreshCapability() }
        .task { await model.examples.refreshCapability() }
        .onDisappear { model.deactivate() }
        .onChange(of: preferences.autoNext) { _ in
            // 当前队列已经按旧偏好准备音频，先停止；下次播放使用新偏好，避免意外多播一句。
            model.suspend()
        }
        .onChange(of: preferences.blindMode) { blind in
            // 跟读面板持有原句和录音草稿，进入盲听时收好草稿；原音频及课文 TTS 继续播放。
            if blind { model.speaking.close(); model.examples.close() }
        }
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
                        completionControls
                        LessonReadingPreferenceControls(preferences: preferences)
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

    /// 整块图文只在非盲听时构建，既减少视图嵌套，也保证辅助功能树不残留隐藏原句。
    @ViewBuilder
    private func visibleLesson(_ lesson: LessonDetail) -> some View {
        // 使用已加载的正文和版本进入听写；版本改变时重建状态，不能沿用旧版题目。
        DictationEntryView(lesson: lesson, service: service)
            .id("\(lesson.id)-\(lesson.version)")
        if lesson.sentences.isEmpty {
            Text("暂无课文内容。")
        }
        if let notice = model.speaking.capabilityMessage {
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
                // 跟读按钮独立于正文播放按钮，避免嵌套 Button 导致录音时误播原音。
                Button {
                    model.openSpeaking(index)
                } label: {
                    Label("跟读", systemImage: "mic")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .disabled(model.speaking.capabilities?.transcriptionAvailable != true)
                .accessibilityLabel("跟读第 \(index + 1) 句")
                .accessibilityIdentifier("lesson.speaking.open.\(index)")
                if let target = model.speaking.target,
                   target.sentenceIndex == index, target.contentVersion == lesson.version {
                    LessonSpeakingView(model: model.speaking, target: target)
                }
            }
            .id(index)
        }
    }

    private var completionControls: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Button {
                // 明确操作立即提交，不等待播放 tick 的节流窗口；重复点按由模型与禁用态共同防护。
                Task { await model.markCompleted() }
            } label: {
                Label(model.isSavingCompletion ? "正在保存…" :
                        (model.completionErrorMessage != nil ? "重试保存完成状态" :
                            (model.completed ? "本课已完成" : "标记本课完成")),
                      systemImage: model.completed ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .buttonStyle(AppButtonStyle(variant: .secondary))
            .disabled(model.isLoading || model.isSavingCompletion || model.lesson?.sentences.isEmpty != false ||
                      (model.completed && model.completionErrorMessage == nil))
            .accessibilityIdentifier("lesson.markCompleted")
            if let message = model.completionErrorMessage {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                    .accessibilityIdentifier("lesson.completionError")
                Button("刷新课文") { Task { await model.retry() } }
                    .disabled(model.isLoading || model.isSavingCompletion)
            }
        }
    }

    private func sentenceRow(_ sentence: LessonSentence, index: Int) -> some View {
        Button { model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext) } label: {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text(sentence.text)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                if preferences.showTranslation, !sentence.translation.isEmpty {
                    Text(sentence.translation)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
            }
            // 字号使用原有正文令牌，放大只改变 Dynamic Type 环境；译文与原文一起缩放。
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .modifier(LessonReadingTextSize(largeText: preferences.largeText))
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
                    model.readSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
                } label: {
                    Label("朗读此句", systemImage: "speaker.wave.2")
                }
                .disabled(!model.reading.configured || model.isLoadingAudio || model.audioErrorMessage != nil)
            }
        }
    }

    @ViewBuilder
    private var audioArea: some View {
        if preferences.blindMode, let lesson = model.lesson, !lesson.sentences.isEmpty {
            // 盲听移除了可点击正文，仍提供不泄露文本的换句入口，单句播放模式也能学完整课。
            HStack {
                Button("上一句") {
                    model.selectSentence(model.currentSentenceIndex - 1, lookAhead: preferences.lookAhead,
                                         autoNext: preferences.autoNext)
                }
                .disabled(model.currentSentenceIndex == 0)
                Spacer()
                Text("第 \(model.currentSentenceIndex + 1) / \(lesson.sentences.count) 句")
                Spacer()
                Button("下一句") {
                    model.selectSentence(model.currentSentenceIndex + 1, lookAhead: preferences.lookAhead,
                                         autoNext: preferences.autoNext)
                }
                .disabled(model.currentSentenceIndex >= lesson.sentences.count - 1)
            }
            .padding(.vertical, Tokens.Spacing.xs)
        }
        if model.media != nil {
            LessonPlayerControls(audio: model.audio,
                                 togglePlayback: { model.togglePlayback(autoNext: preferences.autoNext) },
                                 seek: { model.seek(to: $0, autoNext: preferences.autoNext) }, retry: model.retryAudio)
            if !preferences.autoNext, model.lesson?.sentences.contains(where: { !$0.hasTiming }) == true {
                Text("部分句子没有时间轴，无法逐句播放原音频；请开启自动下一句播放整段。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
        }
        if model.media == nil, model.lesson != nil, !model.isLoadingAudio, model.audioErrorMessage == nil {
            VStack(spacing: Tokens.Spacing.xs) {
                HStack {
                    Button {
                        if model.reading.isReading { model.reading.stop() }
                        else {
                            model.readSentence(model.currentSentenceIndex, lookAhead: preferences.lookAhead,
                                               autoNext: preferences.autoNext)
                        }
                    } label: {
                        Label(model.reading.isReading ? "停止朗读" : (preferences.autoNext ? "从当前句连续朗读" : "朗读当前句"),
                              systemImage: model.reading.isReading ? "stop.fill" : "speaker.wave.2")
                    }
                    .disabled(!model.reading.configured || model.lesson?.sentences.isEmpty == true)
                    .accessibilityIdentifier("lesson.readAll")
                    if model.reading.isChecking { ProgressView("检查朗读服务…") }
                }
                if let notice = model.reading.notice {
                    Text(notice).foregroundStyle(Tokens.Colors.textSecondary)
                    Button("重试朗读服务") { Task { await model.reading.refreshCapability() } }
                        .disabled(model.reading.isChecking)
                }
                Text(model.reading.configured ? (preferences.autoNext ? "从当前句连续朗读至课文结束。" : "每次只朗读当前一句。") : "朗读不可用时仍可记录阅读位置。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
            .padding(.vertical, Tokens.Spacing.xs)
        }
        if model.isLoadingAudio {
            ProgressView("正在读取音频…").padding(.vertical, Tokens.Spacing.xs)
        }
        if let message = model.audioErrorMessage {
            VStack(spacing: Tokens.Spacing.xs) {
                Text(message)
                Button("重试加载音频") { model.retryAudio() }
            }
            .padding(.vertical, Tokens.Spacing.xs)
        }
    }
}

/// 拖动期间用独立草稿驱动滑块，播放 tick 不会把手指正在选择的位置拉回原处。
@MainActor
private struct LessonPlayerControls: View {
    @ObservedObject var audio: LessonAudioPlayer
    // 播放范围由页面模型按阅读偏好决定，底部控件只发送用户操作。
    let togglePlayback: () -> Void
    let seek: (Int) -> Void
    let retry: () -> Void
    @State private var isDragging = false
    @State private var draftPosition = 0.0

    var body: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            HStack(spacing: Tokens.Spacing.md) {
                Button(action: togglePlayback) {
                    Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 44, height: 44)
                }
                .disabled(!audio.isReady)
                .accessibilityLabel(audio.isPlaying ? "暂停" : "播放")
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
            }
            HStack {
                Text(LessonTimeline.timeText(milliseconds: isDragging ? Int(draftPosition) : audio.positionMs))
                Spacer()
                Text(LessonTimeline.timeText(milliseconds: audio.durationMs))
            }
            .monospacedDigit()
            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            if let message = audio.errorMessage {
                Text(message)
                Button("重试加载音频", action: retry)
            }
        }
        .padding(.vertical, Tokens.Spacing.xs)
    }
}

import SwiftUI

@MainActor
struct LessonView: View {
    @StateObject private var model: LessonModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let courseTitle: String

    init(lessonId: String, courseTitle: String, service: LessonsService) {
        self.courseTitle = courseTitle
        _model = StateObject(wrappedValue: LessonModel(lessonId: lessonId, service: service))
    }

    var body: some View {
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
                        if lesson.sentences.isEmpty {
                            Text("暂无课文内容。")
                        }
                        ForEach(Array(lesson.sentences.enumerated()), id: \.offset) { index, sentence in
                            sentenceRow(sentence, index: index)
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
        .safeAreaInset(edge: .bottom) {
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
        .onAppear { Task { await model.activate() } }
        .onDisappear { model.deactivate() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { model.suspend() }
        }
    }

    private func sentenceRow(_ sentence: LessonSentence, index: Int) -> some View {
        Button { model.selectSentence(index) } label: {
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
        .accessibilityHint(model.media != nil && sentence.hasTiming ? "跳转到此句播放" : "记录阅读位置")
    }

    @ViewBuilder
    private var audioArea: some View {
        if model.media != nil {
            LessonPlayerControls(audio: model.audio, seek: model.seek, retry: model.retryAudio)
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
    let seek: (Int) -> Void
    let retry: () -> Void
    @State private var isDragging = false
    @State private var draftPosition = 0.0

    var body: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            HStack(spacing: Tokens.Spacing.md) {
                Button { audio.togglePlayback() } label: {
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

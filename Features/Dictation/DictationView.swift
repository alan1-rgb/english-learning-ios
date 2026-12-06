import SwiftUI

/// 听写页面只显示句号和输入框；参考原文只能从成功提交的 Attempt 中取得并展示。
@MainActor
struct DictationView: View {
    @ObservedObject var model: DictationModel
    @StateObject private var playback: DictationPlaybackModel
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var answerFocused: Bool

    init(model: DictationModel, service: LessonsService) {
        self.model = model
        _playback = StateObject(wrappedValue: DictationPlaybackModel(lesson: model.lesson, service: service))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                Text(model.lesson.title)
                    .designFont(Tokens.Typography.headingSize, relativeTo: .headline, weight: .bold)
                Text("内容版本 \(model.lesson.version)")
                    .foregroundStyle(Tokens.Colors.textSecondary)
                DictationSummaryView(model: model)
                if let sentence = model.sentence {
                    exercise(sentence)
                } else {
                    Text("暂无可听写的句子。")
                }
                historySection
            }
            .padding(Tokens.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("逐句听写")
        .navigationBarTitleDisplayMode(.inline)
        .task { await playback.load() }
        .task { await model.loadHistory() }
        .onDisappear { playback.deactivate() }
        .onChange(of: scenePhase) { phase in
            // 系统失活或进入后台只停止声音，回前台不自动播放，避免泄露下一题或打断用户。
            if phase != .active { playback.stop() }
        }
    }

    private func exercise(_ sentence: LessonSentence) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Picker("听写句子", selection: Binding(
                get: { model.sentenceIndex },
                set: { index in
                    playback.stop()
                    answerFocused = false
                    model.selectSentence(index)
                }
            )) {
                // 展示序号时加一；提交时始终使用正文数组的原始 0-based 索引。
                ForEach(0..<min(model.lesson.sentences.count, 200), id: \.self) { index in
                    Text("第 \(index + 1) 句").tag(index)
                }
            }
            .disabled(!model.canSelect)
            .accessibilityIdentifier("dictation.sentence")
            playbackControls(sentence)
            Text("听完当前句后输入答案，提交后显示原文与逐词对照。")
                .foregroundStyle(Tokens.Colors.textSecondary)
            TextField("输入听到的英文", text: Binding(get: { model.answer }, set: model.updateAnswer), axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($answerFocused)
                .disabled(!model.canEdit)
                .accessibilityIdentifier("dictation.answer")
            if model.answer.utf16.count > 1_000 {
                Text("答案过长，请缩短至 1000 个字符以内（部分符号计两个）。")
                    .foregroundStyle(.red)
            }
            if model.isSubmitting { ProgressView("正在提交并刷新记录…") }
            if let error = model.errorMessage { Text(error).accessibilityIdentifier("dictation.error") }
            if model.pending != nil, !model.isSubmitting {
                Button("重试提交原答案") { submit() }
                    .accessibilityIdentifier("dictation.retrySubmission")
            } else if model.result == nil {
                Button("提交答案") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSubmit)
                    .accessibilityIdentifier("dictation.submit")
            }
            if let result = model.result {
                resultSection(result)
                HStack {
                    Button("开始重试练习") {
                        playback.stop()
                        model.retrySentence()
                    }
                    if model.sentenceIndex + 1 < min(model.lesson.sentences.count, 200) {
                        Button("下一句") {
                            playback.stop()
                            model.selectSentence(model.sentenceIndex + 1)
                        }
                    }
                }
                .disabled(!model.canSelect)
            }
        }
    }

    private func submit() {
        // 提交前立即停止播放，焦点收起；模型也会防重复调用，不能只依赖按钮的禁用外观。
        answerFocused = false
        playback.stop()
        Task { await model.submit() }
    }

    private func playbackControls(_ sentence: LessonSentence) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            HStack {
                Button { playback.play(index: model.sentenceIndex) } label: {
                    Label("播放／重播当前句", systemImage: "play.fill")
                }
                .disabled(!playback.canPlay(sentence) || !model.canSelect)
                Button("停止") { playback.stop() }
            }
            if playback.isLoading { ProgressView("正在准备句子音频…") }
            if let error = playback.errorMessage ?? playback.audio.errorMessage {
                Text(error)
                Button("重试音频") { Task { await playback.load() } }
                    .disabled(playback.isLoading)
            }
            if playback.hasLoaded, playback.media != nil {
                if !sentence.hasTiming {
                    Text("本句缺少有效的字幕时间轴，暂时无法单句播放。可选择其他句子。")
                } else if playback.audio.isReady,
                          DictationMediaRange(sentence: sentence, durationMs: playback.audio.durationMs) == nil {
                    // 有格式正确的字幕不代表文件中真的有这一段声音；不能让按钮空播到文件末尾。
                    Text("本句字幕时间超出音频范围，暂时无法单句播放。可选择其他句子。")
                }
            }
            if playback.hasLoaded, playback.media == nil {
                Text("本课无媒体音频，使用单句朗读。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
                if let notice = playback.reading.notice {
                    Text(notice)
                    Button("重试朗读服务") { Task { await playback.reading.refreshCapability() } }
                        .disabled(playback.reading.isChecking)
                }
            }
        }
    }

    private func resultSection(_ result: DictationAttempt) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Label(result.correct ? "回答正确" : "需要再练习",
                  systemImage: result.correct ? "checkmark.circle" : "xmark.circle")
                .fontWeight(.semibold)
            Text(result.firstAttempt ? "本句本版本的首次作答" : "本句本版本的重试作答")
            Text("你的答案：\(result.answer)")
            Text("参考原文：\(result.expectedText)")
                .accessibilityIdentifier("dictation.expectedText")
            Text("逐词对照")
                .fontWeight(.semibold)
            // 不从 expectedText 重新生成 diff；顺序和词语完全沿用服务端，包括 MATCH 项。
            ForEach(Array(result.diff.enumerated()), id: \.offset) { _, difference in
                let item = difference.presentation
                HStack(alignment: .top, spacing: Tokens.Spacing.xs) {
                    Text(item.label).fontWeight(item.isMatch ? .regular : .semibold)
                    Text(item.text)
                }
                .foregroundStyle(item.isMatch ? Tokens.Colors.textSecondary : Tokens.Colors.textPrimary)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(Tokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text("本课听写历史")
                .designFont(Tokens.Typography.headingSize, relativeTo: .headline, weight: .bold)
            Text("显示服务端返回的最近 100 条记录，包含不同内容版本。")
                .foregroundStyle(Tokens.Colors.textSecondary)
            Button("刷新历史与统计") {
                Task {
                    async let history: Void = model.loadHistory()
                    async let summary: Void = model.loadSummary()
                    _ = await (history, summary)
                }
            }
            .disabled(model.isLoadingHistory || model.isLoadingSummary || model.isSubmitting)
            if model.isLoadingHistory { ProgressView("正在读取历史…") }
            if let error = model.historyError { Text(error) }
            if model.hasLoadedHistory, model.history.isEmpty { Text("本课还没有听写记录。") }
            ForEach(model.history) { attempt in
                // 历史列表不展示答案或原文，防止当前题提交前从历史直接看到标准答案。
                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    Text("第 \(attempt.sentenceIndex + 1) 句 · 版本 \(attempt.contentVersion)")
                    Text("\(attempt.correct ? "答对" : "答错") · \(attempt.firstAttempt ? "首答" : "重试")")
                    Text(attempt.createdAtText)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

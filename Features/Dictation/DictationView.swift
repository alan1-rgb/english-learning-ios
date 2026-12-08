import SwiftUI

/// 听写保持独立页面：先听、再写、提交后才显示参考原文和服务端逐词对照。
/// 本页只编排界面；判分、请求编号、失败重试和音频生命周期仍由原有模型负责。
@MainActor
struct DictationView: View {
    @ObservedObject var model: DictationModel
    @StateObject private var playback: DictationPlaybackModel
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var answerFocused: Bool
    @State private var historyExpanded = false
    // 本轮进度只记录本页收到的成功结果，不从历史或全账号统计推算。
    // Set 会自动去重：同一句再练或网络重试成功，都不会重复增加完成句数。
    @State private var completedSentences: Set<Int> = []

    init(model: DictationModel, service: LessonsService) {
        self.model = model
        _playback = StateObject(wrappedValue: DictationPlaybackModel(lesson: model.lesson, service: service))
    }

    private var sentenceCount: Int { min(model.lesson.sentences.count, 200) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                header
                if let sentence = model.sentence {
                    playbackControls(sentence)
                    answerSection
                    if let result = model.result {
                        resultSection(result)
                        resultActions
                    }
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
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle("逐句听写")
        .navigationBarTitleDisplayMode(.inline)
        .task { await playback.load() }
        .task { await model.loadHistory() }
        .onAppear { recordCompletion(model.result) }
        .onChange(of: model.result) { recordCompletion($0) }
        .onDisappear { playback.deactivate() }
        .onChange(of: scenePhase) { phase in
            // 系统失活或进入后台只停止声音，回前台不自动播放，避免泄露下一题或打断用户。
            if phase != .active { playback.stop() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(model.lesson.title)
                .designFont(Tokens.Typography.headlineSmall.size, relativeTo: .title2, weight: .bold)
                .accessibilityAddTraits(.isHeader)
            if sentenceCount > 0 {
                // 句号同时是原有选句功能的菜单入口；只展示序号，不把课文原句放进菜单。
                Menu {
                    Picker("听写句子", selection: Binding(
                        get: { model.sentenceIndex },
                        set: selectSentence
                    )) {
                        ForEach(0..<sentenceCount, id: \.self) { index in
                            Text("第 \(index + 1) 句").tag(index)
                        }
                    }
                } label: {
                    Label("第 \(model.sentenceIndex + 1) / \(sentenceCount) 句", systemImage: "chevron.down")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .disabled(!model.canSelect)
                .accessibilityLabel("选择听写句子")
                .accessibilityValue("第 \(model.sentenceIndex + 1) 句，共 \(sentenceCount) 句")
                .accessibilityIdentifier("dictation.sentence")

                // 分母沿用接口最多 200 句的限制；跳到末句不会把未提交的前面各句算作完成。
                ProgressView(value: Double(completedSentences.count), total: Double(sentenceCount)) {
                    Text(completedSentences.count == sentenceCount
                         ? "本轮已完成 · \(sentenceCount) / \(sentenceCount) 句"
                         : "本轮已提交 \(completedSentences.count) / \(sentenceCount) 句")
                        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption)
                }
                .progressViewStyle(AppProgressViewStyle())
                .accessibilityIdentifier("dictation.progress")
            }
        }
    }

    private var answerSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            TextField("输入听到的英文", text: Binding(get: { model.answer }, set: model.updateAnswer), axis: .vertical)
                .lineLimit(3...8)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($answerFocused)
                .disabled(!model.canEdit)
                .speakerInputStyle(label: "你的答案")
                .accessibilityIdentifier("dictation.answer")
            if model.result == nil {
                Text("听完再写，提交后查看对照。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
            }
            if model.answer.utf16.count > 1_000 {
                Text("答案过长，请缩短至 1000 个字符以内（部分符号计两个）。")
                    .foregroundStyle(Tokens.Colors.error)
            }
            if model.isSubmitting { ProgressView("正在提交并刷新记录…") }
            if let error = model.errorMessage {
                Text(error).accessibilityIdentifier("dictation.error")
            }
            // 模型没有首字母提示能力，因此只显示提交，不从 lesson.text 自行生成提示。
            // 未确认的提交仍使用原来的重试入口，不能把它当成一次新作答。
            if model.pending != nil, !model.isSubmitting {
                Button { submit() } label: {
                    Text("重试提交原答案").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .accessibilityIdentifier("dictation.retrySubmission")
            } else if model.result == nil {
                Button { submit() } label: {
                    Text("提交").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(!model.canSubmit)
                .accessibilityIdentifier("dictation.submit")
            }
        }
    }

    private func recordCompletion(_ attempt: DictationAttempt?) {
        // 成功作答即算完成，不要求答对；统计刷新失败也不撤销已经确认的提交。
        guard let attempt = attempt, attempt.contentVersion == model.lesson.version,
              (0..<sentenceCount).contains(attempt.sentenceIndex) else { return }
        completedSentences.insert(attempt.sentenceIndex)
    }

    private func selectSentence(_ index: Int) {
        playback.stop()
        answerFocused = false
        model.selectSentence(index)
    }

    private func submit() {
        // 提交前立即停止播放，焦点收起；模型也会防重复调用，不能只依赖按钮的禁用外观。
        answerFocused = false
        playback.stop()
        Task { await model.submit() }
    }

    private func playbackControls(_ sentence: LessonSentence) -> some View {
        let canPlay = playback.canPlay(sentence) && model.canSelect
        return VStack(spacing: Tokens.Spacing.sm) {
            Button { playback.play(index: model.sentenceIndex) } label: {
                VStack(spacing: Tokens.Spacing.sm) {
                    Image(systemName: "play.fill")
                        .designFont(Tokens.Typography.headlineMedium.size, relativeTo: .largeTitle)
                        // 以现有间距组合大播放键尺寸；图标与文案分开，文字放大时可自然换行。
                        .frame(minWidth: Tokens.Spacing.xxl * 3, minHeight: Tokens.Spacing.xxl * 3)
                        .foregroundStyle(canPlay ? Tokens.Colors.onPrimary : Tokens.Colors.textSecondary)
                        .background(canPlay ? Tokens.Colors.primary : Tokens.Colors.card, in: Circle())
                    Text("播放 / 重播本句")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .accessibilityLabel("播放或重播本句")
            .accessibilityHint("每次从当前句句首播放")
            .accessibilityIdentifier("dictation.play")

            HStack(spacing: Tokens.Spacing.lg) {
                Button("停止") { playback.stop() }
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .accessibilityIdentifier("dictation.stop")
                if playback.media != nil {
                    // 媒体倍速直接绑定已有播放器；暂停时改速度不会自行开播。
                    // TTS 没有对应能力，无媒体时不显示一个无法生效的慢放入口。
                    Menu {
                        Picker("播放速度", selection: Binding(get: { playback.audio.rate }, set: playback.audio.setRate)) {
                            ForEach(LessonAudioPlayer.supportedRates, id: \.self) { rate in
                                Text("\(rate.formatted())×").tag(rate)
                            }
                        }
                    } label: {
                        Text("慢放 / 倍速 · \(playback.audio.rate.formatted())×")
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .disabled(!canPlay)
                    .accessibilityLabel("慢放与播放倍速")
                    .accessibilityValue("\(playback.audio.rate.formatted()) 倍")
                    .accessibilityIdentifier("dictation.rate")
                }
            }
            // TTS 的 isReading 包含联网准备阶段；只有 started 回调设置了句号，才表示已开始发声。
            if playback.audio.isPlaying || playback.reading.currentSentenceIndex != nil {
                Text("正在播放本句")
            } else if playback.reading.isReading {
                Text("正在准备本句朗读…")
            }
            playbackNotice(sentence)
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
        .speakerCard()
    }

    /// 音频异常仍放在播放区，保留原来的重试路径；正常使用时只占必要的一行小字。
    private func playbackNotice(_ sentence: LessonSentence) -> some View {
        VStack(spacing: Tokens.Spacing.xs) {
            if playback.isLoading { ProgressView("正在准备句子音频…") }
            if let error = playback.errorMessage ?? playback.audio.errorMessage {
                Text(error)
                Button("重试音频") { Task { await playback.load() } }
                    .disabled(playback.isLoading)
            }
            if playback.hasLoaded, playback.media != nil {
                if !sentence.hasTiming {
                    Text("本句缺少字幕时间轴，请选择其他句子。")
                } else if playback.audio.isReady,
                          DictationMediaRange(sentence: sentence, durationMs: playback.audio.durationMs) == nil {
                    // 有格式正确的字幕不代表文件中真的有这一段声音；不能让按钮空播到文件末尾。
                    Text("本句字幕超出音频范围，请选择其他句子。")
                }
            }
            if playback.hasLoaded, playback.media == nil {
                Text("本课使用单句朗读，暂不支持慢放。")
                if let notice = playback.reading.notice {
                    Text(notice)
                    Button("重试朗读服务") { Task { await playback.reading.refreshCapability() } }
                        .disabled(playback.reading.isChecking)
                }
            }
        }
        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
    }

    private func resultSection(_ result: DictationAttempt) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            HStack(spacing: Tokens.Spacing.xs) {
                // 正确态由图标和文字共同表达；错误标记也有文字说明，不能只靠红绿颜色区分。
                Image(systemName: result.correct ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(result.correct ? Tokens.Colors.success : Tokens.Colors.error)
                Text(result.correct ? "回答正确" : "还有错词，再试一次")
                    .fontWeight(.semibold)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("dictation.result")
            if !result.diff.isEmpty {
                Text("逐词对照")
                    .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption)
                wordComparison(result.diff)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("dictation.diff")
                // 提交后输入框不可编辑且最多显示八行；展开文本可完整阅读长答案和原有换行。
                // 默认收起，避免把完整作答再次平铺在逐词对照旁边。
                DisclosureGroup {
                    Text(result.answer)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("查看完整作答")
                        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption)
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .accessibilityIdentifier("dictation.fullAnswer")
            } else {
                // 服务端允许空 diff，此时保留完整作答供对照，不在客户端重新判分或拆词。
                Text("你的答案：\(result.answer)")
            }
            Text("参考原文：\(result.expectedText)")
                .accessibilityIdentifier("dictation.expectedText")
            Text(result.firstAttempt ? "本句本版本的首次作答" : "本句本版本的重试作答")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    private func wordComparison(_ differences: [DictationDiff]) -> Text {
        // 把服务端按顺序返回的词语接成可自动换行的 Text，而非每个 MATCH 都占一行。
        // 一致词保留普通文字；仅错误项使用强调色、粗体和类型标签，原有 presentation 不变。
        differences.enumerated().reduce(Text("")) { text, entry in
            let item = entry.element.presentation
            let separator = entry.offset == 0 ? Text("") : Text(" ")
            let word = item.isMatch
                ? Text(item.text)
                : Text("〔\(item.label)：\(item.text)〕").bold().foregroundColor(Tokens.Colors.error)
            return text + separator + word
        }
    }

    private var resultActions: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            Button {
                playback.stop()
                answerFocused = false
                model.retrySentence()
            } label: {
                Text("再练一次").frame(maxWidth: .infinity)
            }
            .buttonStyle(.appSecondary)
            .accessibilityIdentifier("dictation.practiceAgain")
            if model.sentenceIndex + 1 < sentenceCount {
                Button { selectSentence(model.sentenceIndex + 1) } label: {
                    Text("下一句").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .accessibilityIdentifier("dictation.next")
            }
        }
        .disabled(!model.canSelect)
    }

    private var historySection: some View {
        // 折叠时页底仅一行入口；版本、全账号统计、刷新和各次记录全部移入展开内容。
        // 仍按原时机加载历史，折叠不会改变请求或提交后的自动刷新行为。
        DisclosureGroup(isExpanded: $historyExpanded) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                Text("内容版本 \(model.lesson.version) · 最近 100 条，含不同版本")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                DictationSummaryView(model: model)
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
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Tokens.Spacing.sm)
        } label: {
            Label("历史记录", systemImage: "clock.arrow.circlepath")
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .accessibilityIdentifier("dictation.history")
        .speakerCard()
    }
}

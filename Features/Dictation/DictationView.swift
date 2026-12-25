import SwiftUI

/// 逐句听写页面：遵循“先听、再写、核对后查看原句与逐词对照”的防泄题闭环。
/// 本次对齐原型布局：把课名/选句、进度条、三控播放栏、倍速/停止、输入区和核对结果收拢到单张主卡片内，
/// 配色全部来自 Speaker 设计系统（Tokens.Colors）；判分、幂等重试和音频播放仍完全交给原有模型处理。
@MainActor
struct DictationView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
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

    /// 后端接口限制单课最多听写前 200 句，界面上的计数与选句菜单保持同一上限。
    private var sentenceCount: Int { min(model.lesson.sentences.count, 200) }

    /// 判断当前是否正在播放音频或准备/朗读 TTS，用于决定“停止”按钮是否需要高亮可点。
    private var isAudioActive: Bool {
        playback.audio.isPlaying || playback.reading.isReading || playback.reading.currentSentenceIndex != nil
    }

    var body: some View {
        ScrollView {
            // 外层只保留“主听写卡片 + 页底折叠历史卡片”两块，减少视觉割裂感。
            VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                mainDictationCard
                historySection
            }
            // 对齐原型：左右 16pt、顶部 8pt、底部 16pt。
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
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

    /// 单张主听写卡片：把听写全流程收拢在一个圆角灰底表面内，内部垂直间距统一为 12pt（Tokens.Spacing.sm）。
    private var mainDictationCard: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            cardHeader
            if let sentence = model.sentence {
                if sentenceCount > 0 {
                    progressBar
                }
                playbackControlRow(sentence)
                speedAndStopRow
                playbackStatusAndNotice(sentence)
                answerInputSection
                actionAndResultSection(sentence)
            } else {
                Text("暂无可听写的句子。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    /// 卡片首行：左侧为粗体课名（允许长标题自然换行），右侧为“当前句 / 总句数”下拉选句菜单。
    private var cardHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.sm) {
            Text(model.lesson.title)
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)

            if sentenceCount > 0 {
                // 句号菜单只显示“第 N 句”序号，绝不把课文原句放进菜单项中，守住防泄题边界。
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
                    HStack(spacing: Tokens.Spacing.xxs) {
                        Text("\(model.sentenceIndex + 1) / \(sentenceCount)")
                            .monospacedDigit()
                        Image(systemName: "chevron.down")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption2, weight: .semibold)
                    }
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                    .foregroundStyle(model.canSelect ? palette.textSecondary.color : palette.textSecondary.color)
                    // 即使视觉上是紧凑的“N / M”文字，仍保留 44pt 最小触控高度方便手指点击。
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .disabled(!model.canSelect)
                .accessibilityLabel("选择听写句子")
                .accessibilityValue("第 \(model.sentenceIndex + 1) 句，共 \(sentenceCount) 句")
                .accessibilityIdentifier("dictation.sentence")
            }
        }
    }

    /// 紧跟首行下方的紧凑进度条：只计算本轮真正提交过的去重句数，跳句不会误算为已完成。
    private var progressBar: some View {
        ProgressView(value: Double(completedSentences.count), total: Double(sentenceCount)) {
            EmptyView()
        } currentValueLabel: {
            Text(DictationPresentation.progressText(completed: completedSentences.count, total: sentenceCount))
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)
        }
        .progressViewStyle(AppProgressViewStyle())
        .accessibilityIdentifier("dictation.progress")
    }

    /// 原型三控播放行：左“上一句”（44×44）、中“朗读当前句”主色大按钮（高 ≥ 56pt）、右“下一句”（44×44）。
    private func playbackControlRow(_ sentence: LessonSentence) -> some View {
        let canPlay = playback.canPlay(sentence) && model.canSelect
        let canPrev = DictationPresentation.canSelectPrevious(index: model.sentenceIndex, canSelect: model.canSelect)
        let canNext = DictationPresentation.canSelectNext(
            index: model.sentenceIndex,
            sentenceCount: sentenceCount,
            canSelect: model.canSelect
        )

        return HStack(spacing: Tokens.Spacing.md) {
            // 上一句按钮：第 1 句或提交锁定期间禁用，不循环跳到末尾，防止误切。
            Button { selectSentence(model.sentenceIndex - 1) } label: {
                Image(systemName: "backward.end.fill")
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                    .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                    .foregroundStyle(canPrev ? palette.textPrimary.color : palette.textSecondary.color)
                    .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                    .overlay {
                        RoundedRectangle(cornerRadius: Tokens.Radius.button)
                            .stroke(palette.border.color, lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .disabled(!canPrev)
            .accessibilityLabel("上一句")
            .accessibilityIdentifier("dictation.previous")

            // 中央主播放按钮：主色实心圆角块承载 28pt 扬声器图标，保留原有 dictation.play 标识。
            Button { playback.play(index: model.sentenceIndex) } label: {
                Image(systemName: "speaker.wave.2.fill")
                    .designFont(Tokens.Typography.titleSize, relativeTo: .title2, weight: .semibold)
                    .frame(maxWidth: .infinity, minHeight: 56)
                    .foregroundStyle(canPlay ? palette.onPrimary.color : palette.textSecondary.color)
                    .background(
                        canPlay ? palette.accentText.color : palette.background.color,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.button)
                    )
                    .overlay {
                        if !canPlay {
                            RoundedRectangle(cornerRadius: Tokens.Radius.button)
                                .stroke(palette.border.color, lineWidth: 1)
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.button))
            }
            .buttonStyle(.plain)
            .disabled(!canPlay)
            .accessibilityLabel("播放或重播本句")
            .accessibilityHint("每次从当前句句首播放")
            .accessibilityIdentifier("dictation.play")

            // 下一句按钮：最后一句或提交锁定期间禁用。
            Button { selectSentence(model.sentenceIndex + 1) } label: {
                Image(systemName: "forward.end.fill")
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                    .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                    .foregroundStyle(canNext ? palette.textPrimary.color : palette.textSecondary.color)
                    .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                    .overlay {
                        RoundedRectangle(cornerRadius: Tokens.Radius.button)
                            .stroke(palette.border.color, lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .disabled(!canNext)
            .accessibilityLabel("下一句")
            .accessibilityIdentifier("dictation.nextSentence")
        }
        .padding(.top, Tokens.Spacing.xxs)
    }

    /// 倍速与辅助行：左侧放倍速菜单（仅课文本身有媒体音频时显示），右侧放“停止”链接按钮。
    /// 遵循防泄题约束，本行不提供由客户端从原句生成的“首字母提示”。
    private var speedAndStopRow: some View {
        let canAdjustRate = model.sentence.map { playback.canPlay($0) && model.canSelect } ?? false
        return HStack(spacing: Tokens.Spacing.sm) {
            if playback.media != nil {
                // 媒体倍速直接绑定已有播放器；暂停时修改速度不会自动开播。
                // TTS 朗读不支持倍速，因此没有媒体文件时隐藏此入口，避免误导用户。
                Menu {
                    Picker("播放速度", selection: Binding(get: { playback.audio.rate }, set: playback.audio.setRate)) {
                        ForEach(LessonAudioPlayer.supportedRates, id: \.self) { rate in
                            Text("\(rate.formatted())×").tag(rate)
                        }
                    }
                } label: {
                    Text("倍速 \(playback.audio.rate.formatted())×")
                        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .medium)
                        .foregroundStyle(canAdjustRate ? palette.accentText.color : palette.textSecondary.color)
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .disabled(!canAdjustRate)
                .accessibilityLabel("慢放与播放倍速")
                .accessibilityValue("\(playback.audio.rate.formatted()) 倍")
                .accessibilityIdentifier("dictation.rate")
            }

            Spacer()

            Button("停止") { playback.stop() }
                .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .medium)
                .foregroundStyle(isAudioActive ? palette.accentText.color : palette.textSecondary.color)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .disabled(!isAudioActive)
                .accessibilityIdentifier("dictation.stop")
        }
    }

    /// 紧凑的播放状态提示与异常重试区：正常空闲时不占多余高度，有状态或报错时清晰呈现。
    private func playbackStatusAndNotice(_ sentence: LessonSentence) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            // TTS 的 isReading 包含联网准备阶段；只有 started 回调设置了句号，才表示已开始发声。
            if playback.audio.isPlaying || playback.reading.currentSentenceIndex != nil {
                Text("正在播放本句")
                    .foregroundStyle(palette.accentText.color)
            } else if playback.reading.isReading {
                Text("正在准备本句朗读…")
                    .foregroundStyle(palette.textSecondary.color)
            }

            if playback.isLoading {
                ProgressView("正在准备句子音频…")
                    .progressViewStyle(AppProgressViewStyle())
            }
            if let error = playback.errorMessage ?? playback.audio.errorMessage {
                Text(error)
                    .foregroundStyle(palette.error.color)
                Button("重试音频") { Task { await playback.load() } }
                    .disabled(playback.isLoading)
            }
            if playback.hasLoaded, playback.media != nil {
                if !sentence.hasTiming {
                    Text("本句缺少字幕时间轴，请选择其他句子。")
                        .foregroundStyle(palette.textSecondary.color)
                } else if playback.audio.isReady,
                          DictationMediaRange(sentence: sentence, durationMs: playback.audio.durationMs) == nil {
                    // 有格式正确的字幕不代表音频文件真的包含这一段；避免空播到文件末尾。
                    Text("本句字幕超出音频范围，请选择其他句子。")
                        .foregroundStyle(palette.textSecondary.color)
                }
            }
            if playback.hasLoaded, playback.media == nil {
                Text("本课使用单句朗读，暂不支持慢放。")
                    .foregroundStyle(palette.textSecondary.color)
                if let notice = playback.reading.notice {
                    Text(notice)
                        .foregroundStyle(palette.textSecondary.color)
                    Button("重试朗读服务") { Task { await playback.reading.refreshCapability() } }
                        .disabled(playback.reading.isChecking)
                }
            }
        }
        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
    }

    /// 卡片内多行答案输入区：去掉外置标签和常驻提示，保持原型干净的四行文本框质感，
    /// 同时保留 VoiceOver 无障碍名称、超长校验和错误信息。
    private var answerInputSection: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            TextField("输入听到的句子…", text: Binding(get: { model.answer }, set: model.updateAnswer), axis: .vertical)
                .lineLimit(4...8)
                .textFieldStyle(.plain)
                .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                .foregroundStyle(palette.textPrimary.color)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($answerFocused)
                .disabled(!model.canEdit)
                .padding(.horizontal, Tokens.Spacing.md)
                .padding(.vertical, Tokens.Spacing.sm)
                // 预留约四行文字的最小高度，让输入框视觉接近原型 rows="4"。
                .frame(minHeight: 104, alignment: .topLeading)
                .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                .overlay {
                    RoundedRectangle(cornerRadius: Tokens.Radius.button)
                        .stroke(palette.border.color, lineWidth: 1)
                }
                .accessibilityLabel("你的答案")
                .accessibilityIdentifier("dictation.answer")

            if model.answer.utf16.count > 1_000 {
                Text("答案过长，请缩短至 1000 个字符以内（部分符号计两个）。")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                    .foregroundStyle(palette.error.color)
            }
            if model.isSubmitting {
                ProgressView("正在提交并刷新记录…")
                    .progressViewStyle(AppProgressViewStyle())
            }
            if let error = model.errorMessage {
                Text(error)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                    .foregroundStyle(palette.error.color)
                    .accessibilityIdentifier("dictation.error")
            }
        }
    }

    /// 提交按钮或已核对结果区：全部内嵌在主卡片底部，未核对显示满宽“核对答案”，
    /// 核对后以细分隔线隔开，依次展示结论、逐词对照、参考原文、译文以及竖排满宽双按钮。
    @ViewBuilder
    private func actionAndResultSection(_ sentence: LessonSentence) -> some View {
        if model.pending != nil, !model.isSubmitting {
            // 未确认的提交必须使用原答案和原请求编号重发，不能伪装成一次全新作答。
            Button { submit() } label: {
                Text("重试提交原答案").frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .accessibilityIdentifier("dictation.retrySubmission")
        } else if let result = model.result {
            Rectangle()
                .fill(palette.border.color)
                .frame(height: 1)
                .padding(.vertical, Tokens.Spacing.xxs)

            resultSection(result, sentence: sentence)
            resultActions
        } else {
            Button { submit() } label: {
                Text("核对答案").frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .disabled(!model.canSubmit)
            .accessibilityIdentifier("dictation.submit")
        }
    }

    /// 服务端核对结果展示：仅在提交拿到 result 后渲染，严格保持“提交前不泄题”。
    private func resultSection(_ result: DictationAttempt, sentence: LessonSentence) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            HStack(spacing: Tokens.Spacing.xs) {
                // 同时使用图标、颜色与文字表达对错，保证色弱或读屏用户都能准确感知。
                Image(systemName: result.correct ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(result.correct ? palette.success.color : palette.error.color)
                Text(result.correct ? "听写正确" : "对照原句 · 还有错词")
                    .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("dictation.result")

            if !result.diff.isEmpty {
                Text("逐词对照")
                    .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption, weight: .medium)
                    .foregroundStyle(palette.textSecondary.color)
                wordComparison(result.diff)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("dictation.diff")
                // 提交后输入框不可编辑且限高；提供折叠区方便核对长作答及原有换行。
                DisclosureGroup {
                    Text(result.answer)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("查看完整作答")
                        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .caption)
                        .foregroundStyle(palette.textSecondary.color)
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .accessibilityIdentifier("dictation.fullAnswer")
            } else {
                // 服务端允许空 diff，此时保留完整作答供对照，不在客户端自行判分或拆词。
                Text("你的答案：\(result.answer)")
            }

            Text("参考原文：\(result.expectedText)")
                .textSelection(.enabled)
                .accessibilityIdentifier("dictation.expectedText")

            // 只有在拿到本次提交结果后，才通过 DictationPresentation 揭示当前句的中文译文。
            if let translation = DictationPresentation.revealedTranslation(sentence: sentence, result: result) {
                Text(translation)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("dictation.translation")
            }

            Text(result.firstAttempt ? "本句本版本的首次作答" : "本句本版本的重试作答")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func wordComparison(_ differences: [DictationDiff]) -> Text {
        // 把服务端按顺序返回的词语拼成可自然换行的 Text：一致词用普通文字，差异项用错误色加粗并带类型标签。
        differences.enumerated().reduce(Text("")) { text, entry in
            let item = entry.element.presentation
            let separator = entry.offset == 0 ? Text("") : Text(" ")
            let word = item.isMatch
                ? Text(item.text)
                : Text("〔\(item.label)：\(item.text)〕").bold().foregroundColor(palette.error.color)
            return text + separator + word
        }
    }

    /// 对齐原型的竖排满宽双操作按钮：上“再练一次”（次按钮），下“下一句”（主按钮，末句隐藏）。
    private var resultActions: some View {
        VStack(spacing: Tokens.Spacing.sm) {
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
        .padding(.top, Tokens.Spacing.xxs)
    }

    /// 页底默认折叠的历史记录独立卡片：保留原有历史与全局统计能力，次要文字统一改为高对比度 textTertiary。
    private var historySection: some View {
        DisclosureGroup(isExpanded: $historyExpanded) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                Text("内容版本 \(model.lesson.version) · 最近 100 条，含不同版本")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                    .foregroundStyle(palette.textSecondary.color)
                DictationSummaryView(model: model)
                Button("刷新历史与统计") {
                    Task {
                        async let history: Void = model.loadHistory()
                        async let summary: Void = model.loadSummary()
                        _ = await (history, summary)
                    }
                }
                .disabled(model.isLoadingHistory || model.isLoadingSummary || model.isSubmitting)
                if model.isLoadingHistory {
                    ProgressView("正在读取历史…")
                        .progressViewStyle(AppProgressViewStyle())
                }
                if let error = model.historyError {
                    Text(error)
                        .foregroundStyle(palette.error.color)
                }
                if model.hasLoadedHistory, model.history.isEmpty {
                    Text("本课还没有听写记录。")
                        .foregroundStyle(palette.textSecondary.color)
                }
                ForEach(model.history) { attempt in
                    // 历史列表刻意不展示答案和原文，避免在听写当前句之前通过历史提前看到标准答案。
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text("第 \(attempt.sentenceIndex + 1) 句 · 版本 \(attempt.contentVersion)")
                        Text("\(attempt.correct ? "答对" : "答错") · \(attempt.firstAttempt ? "首答" : "重试")")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(attempt.correct ? palette.success.color : palette.error.color)
                        Text(attempt.createdAtText)
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
                            .foregroundStyle(palette.textSecondary.color)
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
        // 提交前立即停止播放并收起键盘；模型层也会防止并发重复提交。
        answerFocused = false
        playback.stop()
        Task { await model.submit() }
    }
}

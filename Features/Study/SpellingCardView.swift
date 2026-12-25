import SwiftUI

/// 拼写练习卡片（对齐原型 `.flash` 单输入框与判定后反馈结构）：
/// - 共用 `StudyCardShell` 呈现顶行（来源/序号/收藏）、可滚动中区与底行（上一词 / 左右滑动切换单词 / 下一词）；
/// - 判定前只在卡内展示中文题面、听发音按钮、单行居中英文输入框与「检查拼写」主按钮，绝不泄露单词或音标；
/// - 判定后卡内展示对错反馈（首答错误同时提供可选纠错框），最终评分/下一词按钮统一移至 `StudyView` 卡外下方。
@MainActor
struct SpellingCardView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: StudyModel
    var dismissKeyboardSignal: Int
    var navigate: (StudySwipeDirection) -> Void
    var onEditingChanged: (Bool) -> Void
    /// 记录本视图绑定的卡片 ID，防止退出转场延迟回调时误清下一词的草稿。
    private let cardID: String?
    /// 使用 `@State` 持久保存手势方向锁与偏移量，避免 `@GestureState` 在 `.onEnded` 前被提前重置。
    @State private var drag = StudyCardGesture()
    /// 仅作为手势存活哨兵，系统中断手势时自动复位并触发回弹清理。
    @GestureState private var isDragging = false
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focusedField: Field?
    @State private var showingPrompt = false

    private enum Field: Hashable { case answer, correction }

    init(model: StudyModel, dismissKeyboardSignal: Int = 0,
         pronunciation: DictionaryPronunciationModel? = nil,
         navigate: @escaping (StudySwipeDirection) -> Void = { _ in },
         onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.model = model
        self.dismissKeyboardSignal = dismissKeyboardSignal
        self.navigate = navigate
        self.onEditingChanged = onEditingChanged
        cardID = model.currentCard?.id
        // 与闪卡共用词典真人音频与 TTS 回退；保留注入入口便于播放器生命周期测试。
        _pronunciation = StateObject(wrappedValue: pronunciation ?? DictionaryPronunciationModel(service: model.dictionaryService))
    }

    var body: some View {
        GeometryReader { geometry in
            let currentWordID = model.currentCard?.wordId ?? cardID ?? ""
            StudyCardShell(
                scopeTitle: model.scope.rawValue,
                positionText: "\(model.currentIndex + 1) / \(max(1, model.cards.count))",
                wordID: currentWordID,
                dictionaryService: model.dictionaryService,
                canGoPrevious: model.canGoPrevious,
                canGoNext: model.canGoNext,
                onNavigate: browse,
                centerControl: {
                    Text("左右滑动切换单词")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                },
                content: {
                    spellingBody
                }
            )
            // 非编辑态下支持在卡片区域横滑切词；编辑态把水平手势留给输入框光标移动与文本选择。
            .simultaneousGesture(cardSwipe(width: geometry.size.width))
            .offset(x: CGFloat(drag.offset))
            .transaction { if reduceMotion { $0.animation = nil } }
        }
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .studyMeasured("study.spelling.card")
        .onChange(of: focusedField) { field in
            // 进入输入框编辑态时立即清理残留拖动偏移，避免干扰键盘输入与光标拖动。
            if field != nil { drag.cancel() }
            onEditingChanged(field != nil)
        }
        .onChange(of: dismissKeyboardSignal) { _ in focusedField = nil }
        .onChange(of: model.currentCard?.id) { _ in
            // 切词时停止上一词的音频播放、清除输入焦点并归零手势状态。
            drag.cancel()
            focusedField = nil
            pronunciation.stop()
        }
        .onChange(of: isDragging) { active in
            if active {
                AppHaptics.prepareImpact(.medium)
                return
            }
            // 手势被系统取消而未进入 `.onEnded` 时，带交互弹簧平滑复位卡片偏移。
            guard drag.offset != 0 || drag.isHorizontal != nil else { return }
            withAppAnimation(Tokens.Motion.interactive, reduceMotion: reduceMotion) {
                drag.cancel()
            }
        }
        .onChange(of: model.spellingCheck?.correct) { correct in
            // 拼写首次判定结果返回后，答对发成功触觉、答错发错误触觉，强化即时正负反馈。
            guard let correct else { return }
            if correct {
                AppHaptics.success()
            } else {
                AppHaptics.error()
            }
        }
        .onChange(of: scenePhase) { if $0 != .active { pronunciation.stop() } }
        .onChange(of: showingPrompt) { if $0 { pronunciation.stop() } }
        .onDisappear {
            focusedField = nil
            onEditingChanged(false)
            pronunciation.stop()
            model.clearSpellingDraftOnLeave(cardID: cardID)
        }
        .alert("拼写题面", isPresented: $showingPrompt) {
            Button("返回作答", role: .cancel) { }
        } message: {
            Text(model.spellingPrompt ?? "暂无释义")
        }
    }

    /// 拼写卡中区主体：题面 + 听发音 + 判定前输入框或判定后反馈区（间距对齐原型 10pt）。
    /// 当处于离线模式时，显式禁用本地假判题并引导用户一键切换闪卡继续离线练习，绝不提前泄露正确英文单词。
    private var spellingBody: some View {
        VStack(spacing: 10) {
            promptButton
            // 只把词条交给播放器，不创建隐藏英文 Text，VoiceOver 判定前只读「听发音」。
            SpellingPronunciationButton(
                word: model.word,
                model: pronunciation,
                preferences: session.readingPreferences
            )
            if model.isSpellingDisabledOffline {
                offlineSpellingNotice
            } else if let check = model.spellingCheck {
                resultSection(correct: check.correct)
                if !check.correct {
                    correctionForm
                }
            } else {
                answerForm
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 离线状态下的拼写不可用引导卡片：不伪造拼写判题规则、不泄露答案，提供一键切回闪卡按钮。
    private var offlineSpellingNotice: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            Label("当前离线，拼写练习需要联网校验答案与播放发音", systemImage: "wifi.slash")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .semibold)
                .foregroundStyle(palette.textPrimary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("可切换闪卡模式继续离线练习已缓存单词，评分会在联网后自动补传。")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("切换闪卡离线练习") {
                focusedField = nil
                pronunciation.stop()
                model.switchToFlashcardFromOfflineSpelling()
            }
            .buttonStyle(.appPrimary)
            .accessibilityIdentifier("study.spelling.offlineSwitch")
        }
        .padding(Tokens.Spacing.md)
        .frame(maxWidth: .infinity)
        .background(palette.background.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous))
        .accessibilityIdentifier("study.spelling.offlineNotice")
    }

    /// 中文释义题面按钮：超长释义时点击弹窗查看完整文本，不把英文答案混入题面。
    private var promptButton: some View {
        Button {
            focusedField = nil
            showingPrompt = true
        } label: {
            Text(model.spellingPrompt ?? (model.word == nil ? "正在读取释义…" : "该词暂无释义，请切换闪卡学习。"))
                .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
                .tracking(Tokens.Typography.titleMedium.letterSpacing)
                .multilineTextAlignment(.center)
                .lineLimit(focusedField != nil ? 2 : 3)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看完整释义")
        .accessibilityIdentifier("study.spelling.prompt")
    }

    /// 判定前单行居中英文输入框 + 「检查拼写」主按钮（对齐原型 `.answer.center.eng` 与 `.primary`）。
    private var answerForm: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return VStack(spacing: Tokens.Spacing.sm) {
            TextField("输入英文单词", text: Binding(get: { model.answer }, set: model.updateAnswer))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .focused($focusedField, equals: .answer)
                .disabled(!model.canEditAnswer)
                .onSubmit(checkAnswer)
                .padding(.vertical, 13)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(palette.background.color, in: shape)
                .overlay {
                    shape.strokeBorder(
                        focusedField == .answer ? palette.accentText.color : palette.border.color,
                        lineWidth: 1
                    )
                }
                .accessibilityLabel("首次拼写答案")
                .accessibilityHint("输入英文单词后点检查拼写")
                .studyMeasured("study.spelling.answer")

            if model.answer.utf16.count > 255 {
                Text("答案过长，请缩短后检查。")
                    .font(.caption)
                    .foregroundStyle(palette.error.color)
            }

            Button(action: checkAnswer) {
                Text(model.isCheckingSpelling ? "正在判定…" : (model.firstAnswer == nil ? "检查拼写" : "重试首次拼写判定"))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .disabled(!model.canCheckSpelling)
            .studyMeasured("study.spelling.check")
        }
    }

    /// 判定后结果展示：
    /// - 仅在服务端 practice 返回后才渲染正确答案，网络失败时不会提前泄露拼写；
    /// - 首答正确：绿色提示 + 正确单词 + 引导用户在卡外下方选择回忆难度（困难/良好/简单）；
    /// - 首答错误：红色提示 + 正确拼写，随后下方可做可选纠错，最终在卡外按重来提交。
    private func resultSection(correct: Bool) -> some View {
        VStack(spacing: Tokens.Spacing.xs) {
            if correct {
                Label("拼写正确", systemImage: "checkmark.circle.fill")
                    .designFont(Tokens.Typography.labelMedium.size, relativeTo: .body, weight: .bold)
                    .foregroundStyle(palette.success.color)
                if let word = model.word {
                    Text(word.word)
                        .designFont(Tokens.Typography.titleLarge.size, relativeTo: .title2, weight: .bold)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .multilineTextAlignment(.center)
                        .studyMeasured("study.spelling.solution")
                }
                Text("请在下方选择回忆难度")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
            } else {
                if let word = model.word {
                    VStack(spacing: Tokens.Spacing.xxs) {
                        Label("正确拼写为", systemImage: "xmark.circle.fill")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .semibold)
                            .foregroundStyle(palette.error.color)
                        Text(word.word)
                            .designFont(Tokens.Typography.titleLarge.size, relativeTo: .title2, weight: .bold)
                            .foregroundStyle(palette.error.color)
                            .lineLimit(2)
                            .minimumScaleFactor(0.65)
                            .multilineTextAlignment(.center)
                            .studyMeasured("study.spelling.solution")
                    }
                } else {
                    Label("拼写有误 · 将按重来记录", systemImage: "xmark.circle.fill")
                        .designFont(Tokens.Typography.labelMedium.size, relativeTo: .body, weight: .semibold)
                        .foregroundStyle(palette.error.color)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// 首答错误后的可选纠错输入框：仅帮助巩固拼写，不修改冻结后的首次错误成绩。
    private var correctionForm: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return VStack(spacing: Tokens.Spacing.xxs) {
            HStack(spacing: Tokens.Spacing.xs) {
                TextField("再拼一次（可选纠错）", text: Binding(get: { model.correction }, set: model.updateCorrection))
                    .textFieldStyle(.plain)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.done)
                    .focused($focusedField, equals: .correction)
                    .disabled(!model.canSubmitSpelling)
                    .onSubmit(checkCorrection)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .background(palette.background.color, in: shape)
                    .overlay {
                        shape.strokeBorder(
                            focusedField == .correction ? palette.accentText.color : palette.border.color,
                            lineWidth: 1
                        )
                    }
                    .accessibilityLabel("纠错答案，不改变首次成绩")
                    .studyMeasured("study.spelling.correction")

                Button("检查", action: checkCorrection)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .semibold)
                    .foregroundStyle(palette.accentText.color)
                    .padding(.horizontal, Tokens.Spacing.sm)
                    .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                    .background(palette.surfaceBlue.color, in: shape)
                    .disabled(!model.canCorrectSpelling)
                    .opacity(model.canCorrectSpelling ? 1 : 0.45)
                    .accessibilityIdentifier("study.spelling.correct")
            }

            if model.correction.utf16.count > 255 {
                Text("纠错答案过长，请缩短后检查。")
                    .font(.caption)
                    .foregroundStyle(palette.error.color)
            } else if let check = model.correctionCheck {
                Text(check.correct ? "纠错正确，首次成绩不变" : "还不正确，请对照答案再试")
                    .font(.caption)
                    .foregroundStyle(check.correct ? palette.success.color : palette.error.color)
            }
        }
    }

    private func cardSwipe(width: CGFloat) -> some Gesture {
        // 与闪卡统一使用 `.global` 坐标系，防止卡片跟手偏移改变局部坐标系引起抖动。
        DragGesture(minimumDistance: CGFloat(StudyCardGesture.minimumDistance), coordinateSpace: .global)
            .updating($isDragging) { _, active, _ in
                active = true
            }
            .onChanged { value in
                // 聚焦输入时不抢夺水平拖动，保留 TextField 原本的光标移动与选区交互。
                guard focusedField == nil else { return }
                withAppAnimation(Tokens.Motion.tracking, reduceMotion: reduceMotion) {
                    drag.update(
                        x: Double(value.translation.width),
                        y: Double(value.translation.height),
                        canGoPrevious: model.canGoPrevious,
                        canGoNext: model.canGoNext,
                        canNavigate: model.canNavigate
                    )
                }
            }
            .onEnded { value in
                guard focusedField == nil else {
                    drag.cancel()
                    return
                }
                var settled = drag
                let direction = settled.end(
                    x: Double(value.translation.width),
                    y: Double(value.translation.height),
                    width: Double(width),
                    canGoPrevious: model.canGoPrevious,
                    canGoNext: model.canGoNext,
                    canNavigate: model.canNavigate
                )
                if let direction {
                    drag = settled
                    AppHaptics.medium()
                    browse(direction)
                } else {
                    withAppAnimation(Tokens.Motion.interactive, reduceMotion: reduceMotion) {
                        drag = settled
                    }
                }
            }
    }

    private func browse(_ direction: StudySwipeDirection) {
        focusedField = nil
        pronunciation.stop()
        navigate(direction)
    }

    /// 点击「检查拼写」仅执行服务端首次判定（不自动跳词），让用户看清对错反馈并在卡外选择评分。
    private func checkAnswer() {
        focusedField = nil
        pronunciation.stop()
        Task { await model.checkSpelling() }
    }

    private func checkCorrection() {
        focusedField = nil
        Task { await model.checkCorrection() }
    }
}

/// 单独观察账号口音设置；切换口音立即停播，下一次点击才按新偏好发音，不自动揭题。
@MainActor
private struct SpellingPronunciationButton: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: StudyWord?
    @ObservedObject var model: DictionaryPronunciationModel
    @ObservedObject var preferences: TTSReadingPreferences

    var body: some View {
        Button {
            if model.isBusy { model.stop() }
            else if let word = word {
                let entry = DictionaryWord(id: word.id, word: word.word, phonetic: nil, definition: nil,
                                           translation: nil, pos: nil, collins: nil, oxford: nil,
                                           bnc: nil, frq: nil, exchange: nil, tags: nil, source: nil)
                model.play(word: entry, accent: preferences.pronunciationAccent)
            }
        } label: {
            HStack(spacing: Tokens.Spacing.xs) {
                Image(systemName: model.isBusy ? "stop.fill" : "speaker.wave.2.fill")
                Text(model.isBusy ? "停止播放" : "听发音")
            }
            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .medium)
            .padding(.horizontal, Tokens.Spacing.sm)
            .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accentText.color)
        .disabled(word == nil)
        .accessibilityLabel(model.isBusy ? "停止播放" : "听发音")
        .accessibilityValue(model.notice ?? (model.isPlaying ? "播放中" : model.isBusy ? "加载中" : "未播放"))
        .studyMeasured("study.spelling.pronunciation")
        .onChange(of: preferences.pronunciationAccent) { _ in model.stop() }
    }
}

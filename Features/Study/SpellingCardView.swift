import SwiftUI

/// 拼写卡只在判定后创建正确答案文字；听发音按钮也不把单词或音标放进辅助功能标签。
/// 页面负责发送卡外点击信号，本卡只收起焦点，不因键盘显隐重置已经输入的字母。
@MainActor
struct SpellingCardView: View {
    @ObservedObject var model: StudyModel
    var dismissKeyboardSignal: Int
    var navigate: (StudySwipeDirection) -> Void
    var onEditingChanged: (Bool) -> Void
    // 记录这份视图所属的卡片，退出转场延迟触发时不能清掉下一词的草稿。
    private let cardID: String?
    @GestureState private var drag = StudyCardGesture()
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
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
        // 与闪卡共用词典的真人音频和 TTS 回退；注入入口便于播放器生命周期测试。
        _pronunciation = StateObject(wrappedValue: pronunciation ?? DictionaryPronunciationModel(service: model.dictionaryService))
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 300
            VStack(spacing: Tokens.Spacing.xs) {
                if compact {
                    // 键盘占用高度时将听音放在题面右侧，左侧同宽留白让释义仍位于卡片正中。
                    HStack(spacing: Tokens.Spacing.xxs) {
                        Color.clear.frame(width: Tokens.TabBar.minimumTouchSize, height: 1)
                        prompt(compact: true, width: geometry.size.width)
                        pronunciationButton(compact: true)
                    }
                } else {
                    prompt(compact: false, width: geometry.size.width)
                    pronunciationButton(compact: false)
                }
                Spacer(minLength: 0)
                if let check = model.spellingCheck {
                    result(correct: check.correct)
                    if !check.correct { correctionForm }
                    Spacer(minLength: 0)
                    saveButton
                } else {
                    answerForm
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, Tokens.Spacing.xs)
            // 两侧预留导航触摸带，箭头不会盖住字母格或真实输入框。
            .padding(.horizontal, Tokens.TabBar.minimumTouchSize)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background {
                // 手势只安装在题面和空白背景，TextField 与字母横向滚动仍自行处理拖动。
                Color.clear.contentShape(Rectangle()).gesture(cardSwipe(width: geometry.size.width))
            }
            .overlay {
                StudyCardEdgeNavigation(canGoPrevious: model.canGoPrevious,
                                        canGoNext: model.canGoNext, navigate: browse)
            }
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .accessibilityIdentifier("study.spelling.card")
        .onChange(of: focusedField) { onEditingChanged($0 != nil) }
        .onChange(of: dismissKeyboardSignal) { _ in focusedField = nil }
        .onChange(of: model.currentCard?.id) { _ in
            // 成功评分切词时停止上一词的下载或播放，且不把旧输入焦点带入新题。
            focusedField = nil
            pronunciation.stop()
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

    private func prompt(compact: Bool, width: CGFloat) -> some View {
        Button {
            focusedField = nil
            showingPrompt = true
        } label: {
            Text(model.spellingPrompt ?? (model.word == nil ? "正在读取释义…" : "该词暂无释义，请切换闪卡学习。"))
                .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
                .tracking(Tokens.Typography.titleMedium.letterSpacing)
                .multilineTextAlignment(.center)
                .lineLimit(compact ? 1 : 3).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .buttonStyle(.plain)
        .accessibilityHint("查看完整释义")
        .accessibilityIdentifier("study.spelling.prompt")
        .simultaneousGesture(cardSwipe(width: width))
    }

    private func cardSwipe(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: CGFloat(StudyCardGesture.minimumDistance))
            .updating($drag) { value, state, _ in
                // 起拖时就冻结导航资格，网络请求结束不能让原本被禁止的拖动突然切词。
                state.update(x: Double(value.translation.width), y: Double(value.translation.height),
                             canGoPrevious: model.canGoPrevious, canGoNext: model.canGoNext,
                             canNavigate: model.canNavigate)
            }
            .onEnded { value in
                guard let direction = drag.destination(x: Double(value.translation.width),
                                                       y: Double(value.translation.height), width: Double(width),
                                                       canGoPrevious: model.canGoPrevious,
                                                       canGoNext: model.canGoNext) else { return }
                browse(direction)
            }
    }

    private func browse(_ direction: StudySwipeDirection) {
        focusedField = nil
        pronunciation.stop()
        navigate(direction)
    }

    private func pronunciationButton(compact: Bool) -> some View {
        // 只把词条交给播放器，不创建隐藏的英文 Text；VoiceOver 判定前只会读出“听发音”。
        SpellingPronunciationButton(word: model.word, model: pronunciation,
                                    preferences: session.readingPreferences, compact: compact)
    }

    private var answerForm: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            SpellingLetterInput(text: Binding(get: { model.answer }, set: model.updateAnswer),
                                expectedCount: model.word?.word.count ?? 0,
                                focus: $focusedField, field: .answer,
                                isEnabled: model.canEditAnswer, onSubmit: checkAnswer)
            if model.answer.utf16.count > 255 {
                Text("答案过长，请缩短后检查。")
                    .font(.caption).foregroundStyle(Tokens.Colors.error)
            }
            Button(action: checkAnswer) {
                Text(model.isCheckingSpelling ? "正在判定…" : (model.firstAnswer == nil ? "检查拼写" : "重试首次拼写判定"))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .disabled(!model.canCheckSpelling)
            .studyMeasured("study.spelling.check")
        }
    }

    private func result(correct: Bool) -> some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            Label(correct ? "拼写正确" : "首次错误 · 按忘记评分",
                  systemImage: correct ? "checkmark.circle.fill" : "xmark.circle.fill")
                .designFont(Tokens.Typography.labelMedium.size, relativeTo: .body, weight: .semibold)
                .foregroundStyle(correct ? Tokens.Colors.success : Tokens.Colors.error)
            if let word = model.word {
                // 只有 practice 成功后才创建答案；判定请求失败时也不会提前揭晓正确拼写。
                Text(word.word)
                    .designFont(Tokens.Typography.titleLarge.size, relativeTo: .title2, weight: .bold)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .studyMeasured("study.spelling.solution")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var saveButton: some View {
        Button {
            focusedField = nil
            pronunciation.stop()
            // pending 只能重发原 UUID，不能重新创建成绩；正常首错仍走既有 Again 提交规则。
            Task {
                if model.hasPendingReview { await model.retryReview() }
                else { await model.submitSpelling() }
            }
        } label: {
            Text(model.isSubmitting ? "正在保存…" : model.hasPendingReview ? "重试保存成绩" :
                    model.spellingCheck?.correct == false ? "忘记 · \(model.spellingIntervalText) · 下一词" : "保存并下一词")
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.appPrimary)
        .disabled(model.hasPendingReview ? model.isSubmitting : !model.canSubmitSpelling)
        .accessibilityHint("首次答错按忘记保存，纠错不改变成绩")
        .studyMeasured("study.spelling.next")
    }

    private var correctionForm: some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            HStack(spacing: Tokens.Spacing.xs) {
                TextField("再拼一次（可选纠错）", text: Binding(get: { model.correction }, set: model.updateCorrection))
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.done)
                    .focused($focusedField, equals: .correction)
                    .disabled(!model.canSubmitSpelling)
                    .onSubmit(checkCorrection)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .accessibilityLabel("纠错答案，不改变首次成绩")
                    .studyMeasured("study.spelling.correction")
                Button("检查", action: checkCorrection)
                    .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                    .disabled(!model.canCorrectSpelling)
                    .accessibilityIdentifier("study.spelling.correct")
            }
            if model.correction.utf16.count > 255 {
                Text("纠错答案过长，请缩短后检查。")
                    .font(.caption).foregroundStyle(Tokens.Colors.error)
            } else if let check = model.correctionCheck {
                Text(check.correct ? "纠错正确，首次成绩不变" : "还不正确，请对照答案再试")
                    .font(.caption)
                    .foregroundStyle(check.correct ? Tokens.Colors.success : Tokens.Colors.error)
            }
        }
    }

    private func checkAnswer() {
        focusedField = nil
        pronunciation.stop()
        Task { await model.checkSpellingAndAdvance() }
    }

    private func checkCorrection() {
        focusedField = nil
        Task { await model.checkCorrection() }
    }
}

/// 单独观察账号口音设置；切换口音立即停播，下一次点击才按新偏好发音，不自动揭题。
@MainActor
private struct SpellingPronunciationButton: View {
    let word: StudyWord?
    @ObservedObject var model: DictionaryPronunciationModel
    @ObservedObject var preferences: TTSReadingPreferences
    let compact: Bool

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
                if !compact { Text(model.isBusy ? "停止播放" : "听发音") }
            }
            .designFont(Tokens.Typography.labelMedium.size, relativeTo: .body)
            .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Tokens.Colors.primary)
        .disabled(word == nil)
        .accessibilityLabel(model.isBusy ? "停止播放" : "听发音")
        .accessibilityValue(model.notice ?? (model.isPlaying ? "播放中" : model.isBusy ? "加载中" : "未播放"))
        .studyMeasured("study.spelling.pronunciation")
        .onChange(of: preferences.pronunciationAccent) { _ in model.stop() }
    }
}

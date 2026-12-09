import SwiftUI

/// 点击区域按卡片状态划分：正面上半区听音、下半区翻面；背面和沉浸整卡听音。
/// 左右边缘按钮位于卡面之外的覆盖层，点箭头不会同时触发卡面的播放或翻转。
@MainActor
struct StudyFlashcardView: View {
    let card: StudyCard
    let word: StudyWord?
    @ObservedObject var model: StudyModel
    let width: CGFloat
    let isShowingPreviousCard: Bool
    let navigate: (StudySwipeDirection) -> Void
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var showingDefinition = false
    @GestureState(resetTransaction: Transaction(animation: Tokens.Motion.standard))
    private var drag = StudyCardGesture()

    init(card: StudyCard, word: StudyWord?, model: StudyModel, width: CGFloat,
         isShowingPreviousCard: Bool, pronunciation: DictionaryPronunciationModel? = nil,
         navigate: @escaping (StudySwipeDirection) -> Void) {
        self.card = card
        self.word = word
        self.model = model
        self.width = width
        self.isShowingPreviousCard = isShowingPreviousCard
        self.navigate = navigate
        // 测试可注入播放器；生产仍复用词典真人音频、TTS 回退和当前登录的发音偏好。
        _pronunciation = StateObject(wrappedValue: pronunciation ?? DictionaryPronunciationModel(service: model.dictionaryService))
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 260
            ZStack {
                if model.isImmersive {
                    listeningFace(compact: compact, immersive: true)
                } else {
                    // 隐藏面不接受触摸，也不向 VoiceOver 提供节点；初始正面不创建答案文字。
                    frontFace(compact: compact)
                        .modifier(CardFaceRotation(angle: model.isFlipped ? Tokens.Flashcard.flipAngle : 0,
                                                   reduceMotion: reduceMotion))
                        .allowsHitTesting(!model.isFlipped)
                        .accessibilityHidden(model.isFlipped)
                    if model.isFlipped {
                        listeningFace(compact: compact, immersive: false)
                            .modifier(CardFaceRotation(angle: 0, reduceMotion: reduceMotion))
                            .transition(.modifier(
                                active: CardFaceRotation(angle: -Tokens.Flashcard.flipAngle, reduceMotion: reduceMotion),
                                identity: CardFaceRotation(angle: 0, reduceMotion: reduceMotion)
                            ))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: model.isFlipped)
            .overlay {
                StudyCardEdgeNavigation(canGoPrevious: model.canGoPrevious, canGoNext: model.canGoNext) { direction in
                    pronunciation.stop()
                    navigate(direction)
                }
            }
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        // 短按交给各区域，达到水平位移阈值才切词；纵拖和边界拖动沿用原有回弹规则。
        .gesture(cardDrag)
        .offset(x: CGFloat(drag.offset))
        .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(drag.offset / max(Double(width), 1)) * 18),
                          axis: (x: 0, y: 1, z: 0), perspective: Tokens.Flashcard.perspective)
        .transaction { if reduceMotion { $0.animation = nil } }
        .studyMeasured("study.flashcard")
        .onAppear(perform: enterCard)
        .onChange(of: model.isImmersive) { _ in enterCard() }
        .onChange(of: card.id) { _ in enterCard() }
        .onChange(of: isShowingPreviousCard) { if $0 { pronunciation.stop() } }
        .onChange(of: showingDefinition) { if $0 { pronunciation.stop() } }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
        .onChange(of: scenePhase) { if $0 != .active { pronunciation.stop() } }
        .onDisappear { pronunciation.stop() }
        .sheet(isPresented: $showingDefinition) { definitionSheet }
    }

    private func frontFace(compact: Bool) -> some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                Button(action: play) {
                    VStack(spacing: Tokens.Spacing.xxs) {
                        Spacer(minLength: 0)
                        wordTitle(compact: compact)
                        pronunciationLabel
                            // 背面保留正面用于翻转动画，但只为当前可见的音标添加测量节点。
                            .studyMeasured(model.isFlipped ? "study.pronunciation.hidden" : "study.pronunciation")
                    }
                    .padding(.horizontal, 44)
                    .padding(.bottom, Tokens.Spacing.xs)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height / 2,
                           maxHeight: geometry.size.height / 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(word?.word ?? card.word)，播放单词发音")
                .accessibilityIdentifier("study.front.play")
                Button { model.flip() } label: {
                    VStack {
                        Spacer(minLength: 0)
                        Text("点下半区翻面")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(Tokens.Colors.primary)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("翻面看释义")
                .studyMeasured(model.isFlipped ? "study.recall.hidden" : "study.recall")
            }
        }
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }

    private func listeningFace(compact: Bool, immersive: Bool) -> some View {
        VStack(spacing: compact ? Tokens.Spacing.xxs : Tokens.Spacing.sm) {
            Spacer(minLength: 0)
            if immersive { wordTitle(compact: compact) }
            pronunciationLabel.studyMeasured("study.pronunciation")
            answer(compact: compact)
            Spacer(minLength: 0)
        }
        // 两端留出边缘箭头的点击区域，长释义不会与箭头重叠。
        .padding(.horizontal, 44)
        .padding(.vertical, compact ? 44 : 52)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .onTapGesture(perform: play)
        .accessibilityAction(named: Text("播放单词发音"), play)
        .overlay(alignment: .topLeading) {
            if !immersive {
                // 小图标拥有独立按钮，不让“翻回”穿透到整卡播放手势。
                Button { model.flip() } label: {
                    Text("⟲").font(.system(size: 26))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Tokens.Colors.primary)
                .accessibilityLabel("翻回正面")
                .studyMeasured("study.flip.back")
            }
        }
        .overlay(alignment: .bottom) {
            Button("完整释义") { showingDefinition = true }
                .frame(minWidth: 44, minHeight: 44)
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(Tokens.Colors.primary)
                .accessibilityIdentifier("study.definition.open")
        }
    }

    private func wordTitle(compact: Bool) -> some View {
        Text(word?.word ?? card.word)
            .designFont(compact ? Tokens.Typography.titleSize : Tokens.Typography.headlineLarge.size,
                        relativeTo: .largeTitle, weight: .bold)
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }

    private var pronunciationLabel: some View {
        VStack(spacing: 0) {
            HStack(spacing: Tokens.Spacing.xs) {
                Text(StudyText.readable(word?.phonetic) ?? "暂无音标")
                    .lineLimit(1).minimumScaleFactor(0.7)
                if pronunciation.isBusy && !pronunciation.isPlaying { ProgressView().scaleEffect(0.7) }
                Image(systemName: "speaker.wave.2.fill")
            }
            .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
            if let notice = pronunciation.notice {
                Text(notice)
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .foregroundStyle(Tokens.Colors.primary)
        .accessibilityValue(pronunciation.notice ?? (pronunciation.isPlaying ? "播放中" : "听发音"))
    }

    private func answer(compact: Bool) -> some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            Text(StudyText.readable(word?.translation) ?? StudyText.readable(card.translation) ?? "暂无中文释义")
                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                .lineLimit(compact ? 2 : 4)
                .minimumScaleFactor(0.8)
                .studyMeasured("study.answer")
            if !compact, let definition = StudyText.readable(word?.definition) {
                Text(definition).lineLimit(3)
            }
            if !compact, let pos = StudyText.readable(word?.pos) {
                Text(pos).designFont(Tokens.Typography.captionSize, relativeTo: .caption)
            }
        }
        .multilineTextAlignment(.center)
    }

    private var cardDrag: some Gesture {
        DragGesture(minimumDistance: CGFloat(StudyCardGesture.minimumDistance), coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                transaction.animation = nil
                state.update(x: Double(value.translation.width), y: Double(value.translation.height),
                             canGoPrevious: model.canGoPrevious, canGoNext: model.canGoNext,
                             canNavigate: model.canNavigate)
            }
            .onEnded { value in
                guard let direction = drag.destination(
                    x: Double(value.translation.width), y: Double(value.translation.height), width: Double(width),
                    canGoPrevious: model.canGoPrevious, canGoNext: model.canGoNext
                ) else { return }
                pronunciation.stop()
                navigate(direction)
            }
    }

    private func play() {
        // 单词卡点按始终从头播放当前词；播放器自己释放上一段声音，快速连点也不会叠音。
        pronunciation.play(word: pronunciationWord, accent: session.readingPreferences.pronunciationAccent)
    }

    private func enterCard() {
        pronunciation.stop()
        guard model.mode == .flashcard, model.isImmersive, scenePhase != .background,
              !isShowingPreviousCard, !showingDefinition else { return }
        play()
    }

    private var pronunciationWord: DictionaryWord {
        // 复用视图时 onChange 可能捕获旧卡，始终从模型取得当前单词，避免切词后播放上一词。
        let current = model.currentCard ?? card
        let detail = model.word
        return DictionaryWord(id: current.wordId, word: detail?.word ?? current.word, phonetic: detail?.phonetic,
                              definition: nil, translation: nil, pos: nil, collins: nil, oxford: nil,
                              bnc: nil, frq: nil, exchange: nil, tags: nil, source: nil)
    }

    private var definitionSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text(word?.word ?? card.word).font(.largeTitle.bold())
                    Text(StudyText.readable(word?.translation) ?? StudyText.readable(card.translation) ?? "暂无中文释义")
                    if let definition = StudyText.readable(word?.definition) { Text(definition) }
                    if let pos = StudyText.readable(word?.pos) { Text(pos) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Tokens.Spacing.md)
            }
            .background(Tokens.Colors.background)
            .navigationTitle("完整释义")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingDefinition = false }
                }
            }
        }
    }
}

import SwiftUI

/// 正式学习独立分配卡高；音标是播放按钮，释义区负责翻面，整卡负责横滑，三者各司其职。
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
        // 测试可注入假播放器验证自动播放；生产默认仍复用词典真人发音及 TTS 回退。
        _pronunciation = StateObject(wrappedValue: pronunciation ?? DictionaryPronunciationModel(service: model.dictionaryService))
    }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 260
            VStack(spacing: compact ? 0 : Tokens.Spacing.xs) {
                Text(word?.word ?? card.word)
                    .designFont(compact ? Tokens.Typography.headingSize : Tokens.Typography.titleSize,
                                relativeTo: .title, weight: .bold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { model.flip() }
                StudyCardPronunciationView(
                    word: pronunciationWord, phonetic: StudyText.readable(word?.phonetic),
                    model: pronunciation, preferences: session.readingPreferences
                )
                answer(compact: compact)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { model.flip() }
                    .accessibilityAction(named: Text(model.showsAnswer ? "查看单词" : "翻面看释义"), model.flip)
                if model.showsAnswer {
                    // 卡内只显示可容纳的摘要；完整内容按需展开，不挤走评分，也不裁掉词典数据。
                    Button("完整释义") { showingDefinition = true }
                        .frame(minWidth: 44, minHeight: 44)
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .accessibilityIdentifier("study.definition.open")
                }
            }
            .padding(compact ? Tokens.Spacing.xs : Tokens.Spacing.md)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        // 页面没有 ScrollView；横拖由卡片独占识别。短点按达不到 minimumDistance，仍交给翻面或音标。
        .gesture(cardDrag)
        .offset(x: CGFloat(drag.offset))
        .transaction { if reduceMotion { $0.animation = nil } }
        .accessibilityIdentifier("study.flashcard")
        .onAppear(perform: enterCard)
        .onChange(of: model.isImmersive) { _ in enterCard() }
        .onChange(of: card.id) { _ in enterCard() }
        .onChange(of: isShowingPreviousCard) { showing in
            if showing { pronunciation.stop() }
        }
        .onChange(of: showingDefinition) { showing in
            if showing { pronunciation.stop() }
        }
        .onChange(of: scenePhase) { phase in
            // 回前台不擅自重播；只有进入卡片或主动切入沉浸才自动播放。
            if phase != .active { pronunciation.stop() }
        }
        .onDisappear { pronunciation.stop() }
        .sheet(isPresented: $showingDefinition) { definitionSheet }
    }

    @ViewBuilder private func answer(compact: Bool) -> some View {
        if model.showsAnswer {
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
        } else {
            // 学习正面不创建释义视图，VoiceOver 也不能在翻面前读到隐藏答案。
            Text("先回忆，再点卡翻面")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .studyMeasured("study.recall")
        }
    }

    private var cardDrag: some Gesture {
        DragGesture(minimumDistance: CGFloat(StudyCardGesture.minimumDistance), coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                transaction.animation = nil
                // 记录起拖时资格，详情加载跨越同一次触摸时不能半途解锁切词。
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

    private func enterCard() {
        pronunciation.stop()
        // 队列已有词头，所以无需等待释义/评分请求；同卡详情刷新不会重复触发自动播放。
        // 队列响应可能在后台才回来；此时新卡的 onAppear 不能绕过后台停止规则。
        guard model.mode == .flashcard, model.isImmersive, scenePhase != .background,
              !isShowingPreviousCard, !showingDefinition else { return }
        pronunciation.play(word: pronunciationWord, accent: session.readingPreferences.pronunciationAccent)
    }

    private var pronunciationWord: DictionaryWord {
        // onChange 可能执行上一次视图值捕获的闭包；此刻应读可观察模型中的当前卡，不能读旧 self.card。
        // 这样无论父页面重建卡片还是复用视图，换词都只会播放新词，测试也覆盖两种生命周期。
        let current = model.currentCard ?? card
        let detail = model.word
        return DictionaryWord(id: current.wordId, word: detail?.word ?? current.word, phonetic: detail?.phonetic,
                              definition: nil, translation: nil, pos: nil, collins: nil, oxford: nil,
                              bnc: nil, frq: nil, exchange: nil, tags: nil, source: nil)
    }

    private var definitionSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    Text(word?.word ?? card.word).font(.title.bold())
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

/// 音标整行都是至少 44pt 的触摸区域；播放、下载和停止分别给出可见反馈，不另设大朗读按钮。
@MainActor
private struct StudyCardPronunciationView: View {
    let word: DictionaryWord
    let phonetic: String?
    @ObservedObject var model: DictionaryPronunciationModel
    @ObservedObject var preferences: TTSReadingPreferences

    var body: some View {
        Button {
            if model.isBusy { model.stop() }
            else { model.play(word: word, accent: preferences.pronunciationAccent) }
        } label: {
            HStack(spacing: Tokens.Spacing.xs) {
                Text(phonetic ?? "暂无音标")
                    .lineLimit(1).minimumScaleFactor(0.7)
                if model.isBusy && !model.isPlaying { ProgressView().scaleEffect(0.7) }
                Image(systemName: model.isBusy ? "stop.fill" : "speaker.wave.2.fill")
            }
            .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Tokens.Colors.primary)
        .accessibilityLabel("\(phonetic ?? "暂无音标")，\(model.isBusy ? "停止播放" : "播放发音")")
        .accessibilityValue(model.notice ?? (model.isPlaying ? "播放中" : (model.isBusy ? "加载中" : "未播放")))
        .studyMeasured("study.pronunciation")
        .onChange(of: preferences.pronunciationAccent) { _ in model.stop() }
        .overlay(alignment: .bottom) {
            if let notice = model.notice {
                Text(notice)
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .allowsHitTesting(false)
            }
        }
    }
}

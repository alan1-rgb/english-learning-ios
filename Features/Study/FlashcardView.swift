import SwiftUI

/// 自由练习只接收展示数据和翻面闭包，不依赖 StudyModel 或正式学习的评分服务。
/// 保留笔记本原有入口，避免为了复用卡片而把本地练习接入 FSRS 排期。
struct FlashcardView: View {
    let card: StudyCard
    let word: StudyWord?
    let isFlipped: Bool
    let width: CGFloat
    let flip: () -> Void
    // 笔记本两面使用同一背景令牌，浅色是白卡、深色自动适配；不硬编码 Color.white。
    var usesPlainSurface = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            face(isBack: false)
                .modifier(CardFaceRotation(angle: isFlipped ? Tokens.Flashcard.flipAngle : 0,
                                           reduceMotion: reduceMotion))
                .accessibilityHidden(isFlipped)
            face(isBack: true)
                .modifier(CardFaceRotation(angle: isFlipped ? 0 : -Tokens.Flashcard.flipAngle,
                                           reduceMotion: reduceMotion))
                .accessibilityHidden(!isFlipped)
        }
        .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: isFlipped)
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .onTapGesture(perform: flip)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(isFlipped ? "查看单词" : "翻面看释义"), flip)
        .accessibilityIdentifier("study.flashcard")
    }

    private func face(isBack: Bool) -> some View {
        // 共用文字布局，背景和边框仍由入口决定，保留笔记本的大白卡外观。
        FlashcardFace(card: card, word: word, width: width, isBack: isBack)
            .foregroundStyle(isBack && !usesPlainSurface ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
            .background(usesPlainSurface ? Tokens.Colors.background : (isBack ? Tokens.Colors.primary : Tokens.Colors.card),
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Tokens.Radius.card)
                    .strokeBorder(Tokens.Colors.primary.opacity(0.15), lineWidth: 1)
            }
    }
}

/// 正式学习单独观察 StudyModel，只有这个入口提供沉浸自测、朗读工具栏和滑动切词。
/// 卡内工具栏与翻面区域是兄弟视图：朗读按钮、沉浸开关不进入点按/拖动识别区域。
@MainActor
struct StudyFlashcardView: View {
    let card: StudyCard
    let word: StudyWord?
    @ObservedObject var model: StudyModel
    let width: CGFloat
    let navigate: (StudySwipeDirection) -> Void
    // sheet 不保证触发底层卡片的 onDisappear，因此单独接收回看呈现状态以停止发音。
    let isShowingPreviousCard: Bool
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    // GestureState 在松手或系统取消时自动归零；重置事务只负责回弹，拖动更新不带动画。
    @GestureState(resetTransaction: Transaction(animation: Tokens.Motion.standard))
    private var drag = StudyCardGesture()

    init(card: StudyCard, word: StudyWord?, model: StudyModel, width: CGFloat,
         isShowingPreviousCard: Bool, navigate: @escaping (StudySwipeDirection) -> Void) {
        self.card = card
        self.word = word
        self.model = model
        self.width = width
        self.navigate = navigate
        self.isShowingPreviousCard = isShowingPreviousCard
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(service: model.dictionaryService))
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: Tokens.Spacing.sm) {
                StudyCardPronunciationView(word: pronunciationWord, model: pronunciation,
                                           preferences: session.readingPreferences)
                Toggle("沉浸自测", isOn: Binding(get: { model.isImmersive }, set: model.setImmersive))
                    .tint(Tokens.Colors.primary)
                    .accessibilityHint("开启后隐藏释义与译文，只保留单词面")
                    .accessibilityIdentifier("study.immersive")
            }
            .padding(Tokens.Spacing.lg)

            ZStack {
                if model.isImmersive {
                    // 不采用模糊或遮罩，避免动画中泄露答案，也避免辅助功能仍能访问隐藏文字。
                    face(isBack: false)
                } else {
                    face(isBack: false)
                        .modifier(CardFaceRotation(angle: model.isFlipped ? Tokens.Flashcard.flipAngle : 0,
                                                   reduceMotion: reduceMotion))
                        .accessibilityHidden(model.isFlipped)
                    face(isBack: true)
                        .modifier(CardFaceRotation(angle: model.isFlipped ? 0 : -Tokens.Flashcard.flipAngle,
                                                   reduceMotion: reduceMotion))
                        .accessibilityHidden(!model.isFlipped)
                }
            }
            .animation(reduceMotion || model.isImmersive ? nil : Tokens.Motion.flashcard, value: model.isFlipped)
            .contentShape(Rectangle())
            // 排他组合保证一次触摸只会拖动或翻面；同时识别让外层 ScrollView 继续处理竖向滚动。
            .simultaneousGesture(cardDrag.exclusively(before: TapGesture().onEnded { model.flip() }))
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: Text(model.isFlipped ? "查看单词" : "翻面看释义"), model.flip)
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .background(Tokens.Colors.background, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.card)
                .strokeBorder(Tokens.Colors.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .offset(x: CGFloat(drag.offset))
        .transaction { transaction in
            // “减少动态效果”关闭回弹动画，但仍显示真实拖动位置，保留操作反馈。
            if reduceMotion { transaction.animation = nil }
        }
        .accessibilityIdentifier("study.flashcard")
        .onChange(of: model.currentCard?.id) { _ in pronunciation.stop() }
        .onChange(of: isShowingPreviousCard) { showing in
            // 取消进行中的下载及播放，避免回看 A 时仍响起当前词 B 的发音。
            if showing { pronunciation.stop() }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
        .onDisappear { pronunciation.stop() }
    }

    private var cardDrag: some Gesture {
        // 全局坐标不随卡片 offset 移动，避免跟手位移被自身的位置变化反复抵消。
        DragGesture(minimumDistance: CGFloat(StudyCardGesture.minimumDistance), coordinateSpace: .global)
            .updating($drag) { value, state, transaction in
                transaction.animation = nil
                // 即使正在加载也记录起拖方向和资格，不能在同一次触摸中途解锁切词。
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

    private func face(isBack: Bool) -> some View {
        // 共享卡面只负责文字布局；沉浸时是否创建答案面仍由上面的 ZStack 决定。
        FlashcardFace(card: card, word: word, width: width, isBack: isBack, isImmersive: model.isImmersive)
    }

    private var pronunciationWord: DictionaryWord {
        // 发音只需要词条 ID 与英文；使用队列信息即可播放，不必为朗读重复请求词条详情。
        DictionaryWord(id: card.wordId, word: word?.word ?? card.word, phonetic: nil,
                       definition: nil, translation: nil, pos: nil, collins: nil, oxford: nil,
                       bnc: nil, frq: nil, exchange: nil, tags: nil, source: nil)
    }
}

/// 两种入口复用同一份词条文字、空值回退和尺寸布局，不在这里处理手势或提交评分。
/// 两面同时布局时高度保持稳定；长释义可撑高卡片，由外层 ScrollView 处理滚动。
private struct FlashcardFace: View {
    let card: StudyCard
    let word: StudyWord?
    let width: CGFloat
    let isBack: Bool
    var isImmersive = false

    var body: some View {
        VStack(spacing: Tokens.Spacing.lg) {
            Spacer(minLength: Tokens.Spacing.lg)
            if isBack {
                Text(nonempty(word?.translation) ?? nonempty(card.translation) ?? "暂无中文释义")
                    .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                if let definition = nonempty(word?.definition) {
                    Text(definition)
                        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                }
                if let pos = nonempty(word?.pos) {
                    Text("词性：\(pos)")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                }
            } else {
                Text(word?.word ?? card.word)
                    .designFont(Tokens.Typography.titleSize, relativeTo: .largeTitle, weight: .bold)
                Text(word == nil ? "正在读取音标…" : (nonempty(word?.phonetic) ?? "暂无音标"))
                    .designFont(Tokens.Typography.subheadingSize, relativeTo: .body)
            }
            Spacer(minLength: Tokens.Spacing.lg)
            Text(isImmersive ? "沉浸自测中 · 关闭开关后可翻面"
                 : (isBack ? "点按查看单词" : "点按翻面看释义"))
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
        }
        .multilineTextAlignment(.center)
        .padding(Tokens.Spacing.xl)
        .frame(maxWidth: .infinity, minHeight: width / Tokens.Flashcard.aspectRatio)
    }

    private func nonempty(_ text: String?) -> String? {
        // 与拼写题面共用展示清理：ECDICT 的字面 \\n 应呈现为真正换行，不改动服务端原始数据。
        StudyText.readable(text)
    }
}

/// 独立观察阅读偏好，口音在设置页改变后能及时生效；真人音频失败仍展示现有服务的回退说明。
@MainActor
private struct StudyCardPronunciationView: View {
    let word: DictionaryWord
    @ObservedObject var model: DictionaryPronunciationModel
    @ObservedObject var preferences: TTSReadingPreferences

    var body: some View {
        VStack(spacing: Tokens.Spacing.xs) {
            Button {
                if model.isBusy { model.stop() }
                else { model.play(word: word, accent: preferences.pronunciationAccent) }
            } label: {
                HStack {
                    if model.isBusy && !model.isPlaying { ProgressView() }
                    Label(model.isBusy ? "停止朗读" : "朗读单词",
                          systemImage: model.isBusy ? "stop.fill" : "speaker.wave.2.fill")
                }
                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .buttonStyle(.bordered)
            .tint(Tokens.Colors.primary)
            .accessibilityHint("只朗读单词，不翻面")
            .accessibilityIdentifier("study.pronunciation")
            if let notice = model.notice {
                Text(notice)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
        }
        .onChange(of: preferences.pronunciationAccent) { _ in model.stop() }
    }
}

private struct CardFaceRotation: AnimatableModifier {
    var angle: Double
    let reduceMotion: Bool

    // SwiftUI 在 0° 与 180° 之间逐帧插值；每帧按实际角度决定哪一面可见。
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content
            .opacity(abs(angle) < 90 ? 1 : 0)
            .rotation3DEffect(
                .degrees(reduceMotion ? 0 : angle), axis: (x: 0, y: 1, z: 0),
                perspective: Tokens.Flashcard.perspective
            )
    }
}

/// 切词只平移卡片；动画时长复用闪卡令牌，四档评分仍是独立按钮。
struct StudyCardSlide: ViewModifier {
    let x: CGFloat
    let y: CGFloat
    let angle: Double

    func body(content: Content) -> some View {
        content.rotationEffect(.degrees(angle)).offset(x: x, y: y)
    }
}

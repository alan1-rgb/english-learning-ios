import SwiftUI

/// 闪卡视图（对齐原型 `.flash` 同面展开结构）：
/// - 共用 `StudyCardShell` 呈现顶行（来源/序号/收藏）、可滚动中区和底行（上一词/翻面/下一词）；
/// - 翻面或沉浸模式均保留英文单词与音标发音按钮，在下方展开中文释义、英文释义块与「完整释义 ›」；
/// - 正面（`model.showsAnswer == false`）绝不创建释义视图，避免向 VoiceOver 泄露答案。
@MainActor
struct StudyFlashcardView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let card: StudyCard
    let word: StudyWord?
    @ObservedObject var model: StudyModel
    let width: CGFloat
    let isShowingPreviousCard: Bool
    /// 可选跳转回调：由 `StudyView` 传入时走外层 NavigationStack 推入完整的 `DictionaryWordDetailView`。
    let onOpenDefinition: ((String) -> Void)?
    let navigate: (StudySwipeDirection) -> Void
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// 使用 `@State`（而非 `@GestureState`）保存手势方向锁与跟手偏移：
    /// SwiftUI 在执行 `.onEnded` 之前会先重置 `@GestureState`，导致旧版在 `.onEnded` 读到的永远是初始空状态；
    /// 改为 `@State` 后可跨 `onChanged → onEnded` 完整保留方向锁与资格标记。
    @State private var drag = StudyCardGesture()
    /// 仅作为手势存活哨兵：若触摸被系统中断（来电/侧滑/ScrollView 抢占）而未回调 `onEnded`，
    /// `isDragging` 会自动复位为 `false`，触发下方 `.onChange(of: isDragging)` 清理半偏移状态。
    @GestureState private var isDragging = false

    init(card: StudyCard, word: StudyWord?, model: StudyModel, width: CGFloat,
         isShowingPreviousCard: Bool, pronunciation: DictionaryPronunciationModel? = nil,
         onOpenDefinition: ((String) -> Void)? = nil,
         navigate: @escaping (StudySwipeDirection) -> Void) {
        self.card = card
        self.word = word
        self.model = model
        self.width = width
        self.isShowingPreviousCard = isShowingPreviousCard
        self.onOpenDefinition = onOpenDefinition
        self.navigate = navigate
        // 测试可注入播放器；生产仍复用词典真人音频、TTS 回退和当前登录的发音偏好。
        _pronunciation = StateObject(wrappedValue: pronunciation ?? DictionaryPronunciationModel(service: model.dictionaryService))
    }

    var body: some View {
        StudyCardShell(
            scopeTitle: model.scope.rawValue,
            positionText: "\(model.currentIndex + 1) / \(max(1, model.cards.count))",
            wordID: card.wordId,
            dictionaryService: model.dictionaryService,
            canGoPrevious: model.canGoPrevious,
            canGoNext: model.canGoNext,
            onNavigate: { direction in
                pronunciation.stop()
                navigate(direction)
            },
            centerControl: {
                bottomCenterControl
            },
            content: {
                cardBody
            }
        )
        .foregroundStyle(palette.textPrimary.color)
        // 使用 simultaneousGesture：竖向拖动交给卡片内 ScrollView 阅读长释义，横向拖动达到阈值触发切词。
        .simultaneousGesture(cardDrag)
        .offset(x: CGFloat(drag.offset))
        .rotation3DEffect(.degrees(reduceMotion ? 0 : Double(drag.offset / max(Double(width), 1)) * 18),
                          axis: (x: 0, y: 1, z: 0), perspective: Tokens.Flashcard.perspective)
        .transaction { if reduceMotion { $0.animation = nil } }
        .studyMeasured("study.flashcard")
        .onAppear(perform: enterCard)
        .onChange(of: model.isImmersive) { _ in enterCard() }
        .onChange(of: card.id) { _ in
            // 切换到新卡片时立刻清理旧卡片的偏移状态，防止残留位移带入下一词。
            drag.cancel()
            enterCard()
        }
        .onChange(of: isDragging) { active in
            if active {
                // 起手开始拖拽时提前预热中等冲击触觉，滑过切词阈值瞬间零延迟响应。
                AppHaptics.prepareImpact(.medium)
                return
            }
            // 手势被系统取消而跳过 `.onEnded` 时，带手势交互弹簧平滑复位居中，防止停在半偏移态。
            guard drag.offset != 0 || drag.isHorizontal != nil else { return }
            withAppAnimation(Tokens.Motion.interactive, reduceMotion: reduceMotion) {
                drag.cancel()
            }
        }
        .onChange(of: isShowingPreviousCard) { if $0 { pronunciation.stop() } }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
        .onChange(of: scenePhase) { if $0 != .active { pronunciation.stop() } }
        .onDisappear { pronunciation.stop() }
    }

    /// 卡片主体内容：无论正面、背面还是沉浸态，顶部都保留单词与音标发音按钮；
    /// 点击主体空白区在非沉浸态触发翻面，在沉浸态播放发音，内部独立按钮优先响应且不冒泡。
    private var cardBody: some View {
        // 正面只有单词、非泄题学习状态胶囊、音标与轻量引导语，用 10pt 保持居中舒展；
        // 揭晓释义后音标按钮（44pt 触控热区）上下本身已有透明留白，改为 4pt 间距可让小屏短释义免滚动一屏完整可见。
        VStack(spacing: model.showsAnswer ? 4 : 10) {
            // 仅在闪卡正面展示学习状态与词性胶囊（如「待复习 · adj.」），绝不包含任何中英文释义，
            // 既提升正面视觉层次感，又严格防止向界面或 VoiceOver 泄露答案。
            if !model.showsAnswer, let metaText = frontMetaText {
                Text(metaText)
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                    .foregroundStyle(palette.accentText.color)
                    .padding(.horizontal, Tokens.Spacing.sm)
                    .padding(.vertical, 5)
                    .background(palette.surfaceBlue.color, in: Capsule())
                    .accessibilityIdentifier("study.front.meta")
            }
            wordTitle
            pronunciationButton
            if model.showsAnswer {
                answerSection
                    // 使用纯淡入淡出转场而非 .move(edge: .bottom)：
                    // .move(edge: .bottom) 在翻面起始帧会把释义块向下偏移整个区块高度，
                    // 既容易在小屏上短暂滑出卡片底栏与安全区，又会让布局测量读到未落位的过渡坐标。
                    .transition(reduceMotion ? .identity : .opacity)
            } else {
                // 正面底部轻量回忆引导语：使用可读辅助色 textTertiary，帮助用户形成「先回忆再点翻面」的节奏。
                Text("先在心里回忆释义，轻点卡片查看答案")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Tokens.Spacing.xs)
                    .accessibilityIdentifier("study.front.hint")
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            if model.isImmersive {
                play()
            } else {
                // 闪卡翻面伴随轻触觉反馈，明确告知用户卡面已翻转。
                AppHaptics.light()
                model.flip()
            }
        }
        .appAnimation(Tokens.Motion.flashcard, value: model.showsAnswer, reduceMotion: reduceMotion)
    }

    /// 组装正面非泄题元信息（学习阶段 + 可选词性）：
    /// 只读取 `card.state` 与 `word?.pos`，绝不读取任何翻译或释义字段，从数据源头保证不泄题。
    private var frontMetaText: String? {
        let stateLabel: String?
        switch card.state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "new":
            stateLabel = "新词"
        case "review":
            stateLabel = "待复习"
        case "relearning", "learning":
            stateLabel = "重学中"
        default:
            stateLabel = nil
        }
        let parts = [stateLabel, StudyText.readable(word?.pos)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 单词主标题：正面保持原型 `2.3em`（约 36pt，超过 14 字符降到 25pt）；
    /// 揭晓释义后柔和收紧到 28pt（长词 22pt），把更多纵向空间留给中英文释义和「完整释义」入口。
    private var wordTitle: some View {
        let text = word?.word ?? card.word
        let fontSize: CGFloat = model.showsAnswer
            ? (text.count > 14 ? 22 : 28)
            : (text.count > 14 ? 25 : 36)
        return Text(text)
            .designFont(fontSize, relativeTo: .largeTitle, weight: .bold)
            .tracking(-0.8)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .studyMeasured("study.word")
    }

    /// 独立音标发音按钮：最小触控高度 44pt，点击只播音、不触发外层翻面。
    private var pronunciationButton: some View {
        Button(action: play) {
            VStack(spacing: 2) {
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(formattedPhonetic)
                        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if pronunciation.isBusy && !pronunciation.isPlaying {
                        ProgressView().scaleEffect(0.7)
                    }
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.subheadline.weight(.semibold))
                }
                // 正面为音标发音按钮叠加轻盈的 Speaker 浅蓝胶囊底衬，强化正面视觉重心与可点击提示；
                // 背面释义展开后撤去胶囊底衬，避免与下方释义块争抢注意力，同时保持最小 44pt 触控区不变。
                .padding(.horizontal, model.showsAnswer ? Tokens.Spacing.sm : Tokens.Spacing.md)
                .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                .background {
                    if !model.showsAnswer {
                        Capsule().fill(palette.surfaceBlue.color)
                    }
                }
                if let notice = pronunciation.notice {
                    Text(notice)
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accentText.color)
        .accessibilityLabel("\(word?.word ?? card.word)，播放单词发音")
        .accessibilityValue(pronunciation.notice ?? (pronunciation.isPlaying ? "播放中" : "听发音"))
        .studyMeasured("study.pronunciation")
    }

    /// 如果后端返回的音标没有自带斜杠或中括号，补齐为 `/phonetic/` 贴合原型风格。
    private var formattedPhonetic: String {
        guard let raw = StudyText.readable(word?.phonetic) else { return "暂无音标" }
        if raw.hasPrefix("/") || raw.hasPrefix("[") { return raw }
        return "/\(raw)/"
    }

    /// 揭晓后的释义区块：
    /// 1) 居中中文释义；
    /// 2) 仅当后端有真实英文释义或词性时展示左对齐次级块（绝不编造例句）；
    /// 3) 「完整释义 ›」链接，跳转至完整的 `DictionaryWordDetailView`。
    private var answerSection: some View {
        // 内部块之间使用紧凑间距（8pt；「完整释义」按钮本身有 44pt 触控热区，上下自带透明留白），
        // 确保 375×667 小屏下常规词条翻面后无需滚动即可完整看到中文、英文释义块与「完整释义」按钮。
        VStack(spacing: Tokens.Spacing.xs) {
            Text(StudyText.readable(word?.translation) ?? StudyText.readable(card.translation) ?? "暂无中文释义")
                .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title3, weight: .semibold)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .studyMeasured("study.answer")

            if let definition = StudyText.readable(word?.definition) ?? StudyText.readable(word?.pos) {
                let extraPos = StudyText.readable(word?.definition) != nil ? StudyText.readable(word?.pos) : nil
                VStack(alignment: .leading, spacing: 3) {
                    Text(definition)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .foregroundStyle(palette.textPrimary.color)
                        .fixedSize(horizontal: false, vertical: true)
                    if let pos = extraPos {
                        Text(pos)
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(palette.background.color, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(palette.border.color, lineWidth: 1)
                }
                .studyMeasured("study.definition.block")
            }

            definitionLink
        }
    }

    /// 「完整释义 ›」入口：优先使用外层 `StudyView` 的 NavigationStack 路由，独立挂载时用 NavigationLink 兜底。
    @ViewBuilder
    private var definitionLink: some View {
        let label = HStack(spacing: 3) {
            Text("完整释义")
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
        }
        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .medium)
        .foregroundStyle(palette.accentText.color)
        .padding(.horizontal, Tokens.Spacing.sm)
        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
        .contentShape(Rectangle())

        if let onOpenDefinition {
            Button {
                pronunciation.stop()
                onOpenDefinition(card.wordId)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .studyMeasured("study.definition.open")
        } else {
            NavigationLink {
                DictionaryWordDetailView(wordID: card.wordId, service: model.dictionaryService)
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                label
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded { pronunciation.stop() })
            .studyMeasured("study.definition.open")
        }
    }

    /// 卡片底行中间区：
    /// - 非沉浸闪卡显示「翻面图标 + 点击翻面 / 翻回正面」按钮，保留 study.recall / study.flip.back 测量点；
    /// - 沉浸闪卡直接展示译文，底行中间提示「左右滑动切换单词」。
    @ViewBuilder
    private var bottomCenterControl: some View {
        if model.isImmersive {
            Text("左右滑动切换单词")
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        } else {
            Button {
                AppHaptics.light()
                model.flip()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.medium))
                    Text(model.isFlipped ? "翻回正面" : "点击翻面")
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .medium)
                }
                .foregroundStyle(palette.accentText.color)
                .padding(.horizontal, Tokens.Spacing.sm)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.isFlipped ? "翻回正面" : "翻面看释义")
            .studyMeasured(model.isFlipped ? "study.flip.back" : "study.recall")
        }
    }

    private var cardDrag: some Gesture {
        DragGesture(minimumDistance: CGFloat(StudyCardGesture.minimumDistance), coordinateSpace: .global)
            .updating($isDragging) { _, active, _ in
                active = true
            }
            .onChanged { value in
                // 拖拽中走方案 B 80ms `tracking` 极快跟手弹簧，过滤手指细微抖动且保持几乎零延迟；
                // 开启系统「减弱动态效果」时由 `withAppAnimation` 自动退回无动画直接更新。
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
                // 在局部变量上完成结算并复位状态机，随后决定是立刻切词还是带交互弹簧复位。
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
                    pronunciation.stop()
                    // 划过切词阈值触发中等冲击触觉，与回弹归位的柔和触觉形成清晰区分。
                    AppHaptics.medium()
                    navigate(direction)
                } else {
                    withAppAnimation(Tokens.Motion.interactive, reduceMotion: reduceMotion) {
                        drag = settled
                    }
                    if drag.offset != 0 {
                        AppHaptics.soft()
                    }
                }
            }
    }

    private func play() {
        // 单词卡点按始终从头播放当前词；播放器自己释放上一段声音，快速连点也不会叠音。
        pronunciation.play(word: pronunciationWord, accent: session.readingPreferences.pronunciationAccent)
    }

    private func enterCard() {
        pronunciation.stop()
        guard model.mode == .flashcard, model.isImmersive, scenePhase != .background,
              !isShowingPreviousCard else { return }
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
}

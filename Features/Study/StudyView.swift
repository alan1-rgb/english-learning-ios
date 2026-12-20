import SwiftUI

/// 根布局已经扣除底栏和键盘；本页将紧凑顶栏、进度、伸缩卡片和评分按顺序排在安全区内。
@MainActor
struct StudyView: View {
    @ObservedObject var model: StudyModel
    // 只有根学习页提供单词中心，中心里的闪卡弹层不再递归打开自己。
    var today: TodayModel? = nil
    @State private var showingPreviousCard = false
    @State private var showingHelp = false
    @State private var showingError = false
    @State private var isSpellingEditing = false
    @State private var dismissKeyboardSignal = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            VStack(spacing: Tokens.Spacing.xxs) {
                header
                // 编辑时让出分段行的高度；这只改变布局，不重建模型，也不清除已输入的字母。
                if !isSpellingEditing { modePickers }
                progress
                status
                GeometryReader { geometry in
                    ZStack { cardContent(size: geometry.size) }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        // 动画放在身份不变的容器上，新旧卡才会共同参加切词转场。
                        .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: model.currentCard?.id)
                }
                if model.showsRatings, model.currentCard != nil {
                    StudyRatingButtons(
                        canRate: model.canRate,
                        intervalText: { model.preview?.intervalText(for: $0) ?? "读取中…" },
                        identifierPrefix: "study", compact: true
                    ) { rating in
                        Task { await model.rate(rating) }
                    }
                }
            }
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.vertical, Tokens.Spacing.xxs)
            .background {
                // 只有卡片外的空白接收这个点击；TextField 自己的光标、选择和粘贴仍正常工作。
                Tokens.Colors.background
                    .contentShape(Rectangle())
                    .onTapGesture { dismissKeyboardSignal += 1 }
            }
            .overlay(alignment: .topTrailing) {
                if showingHelp { helpBubble.padding(Tokens.Spacing.sm) }
            }
            .navigationTitle("单词")
            .navigationBarTitleDisplayMode(.inline)
            // 系统导航栏高度固定，根页使用 36pt 自绘标题行；推入的详情显式恢复系统返回栏。
            .toolbar(.hidden, for: .navigationBar)
            .task(id: model.scope) { await model.loadIfNeeded() }
            .onChange(of: model.currentCard?.id) { _ in isSpellingEditing = false }
            .onChange(of: model.mode) { _ in isSpellingEditing = false }
            .sheet(isPresented: $showingPreviousCard) {
                if let card = model.lastCompletedCard { StudyPreviousCardView(card: card) }
            }
            .alert("学习提示", isPresented: $showingError) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    private var header: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            Text("单词")
                .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .semibold)
            Spacer(minLength: Tokens.Spacing.xs)
            NavigationLink {
                GrammarView(service: model.grammarService).toolbar(.visible, for: .navigationBar)
            } label: {
                Image(systemName: "text.book.closed").frame(width: 44, height: 36)
            }
            .accessibilityLabel("语法")
            .accessibilityIdentifier("study.grammar")
            NavigationLink {
                MatchingView(service: model.matchingService).toolbar(.visible, for: .navigationBar)
            } label: {
                Image(systemName: "square.grid.2x2").frame(width: 44, height: 36)
            }
            .accessibilityLabel("配对练习")
            .accessibilityIdentifier("study.matching")
            NavigationLink {
                NotebookView(service: model.notebookService).toolbar(.visible, for: .navigationBar)
            } label: {
                Image(systemName: "bookmark").frame(width: 44, height: 36)
            }
            .accessibilityLabel("生词本")
            .accessibilityIdentifier("study.notebook")
            Button { showingHelp.toggle() } label: {
                Image(systemName: "questionmark.circle").frame(width: 44, height: 36)
            }
            .accessibilityLabel(showingHelp ? "关闭操作说明" : "操作说明")
            .accessibilityIdentifier("study.help")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Tokens.Colors.primary)
        .studyMeasured("study.header")
        .simultaneousGesture(TapGesture().onEnded { dismissKeyboardSignal += 1 })
    }

    private var modePickers: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            capsule {
                ForEach(StudyModel.Mode.allCases, id: \.self) { mode in
                    segment(mode.rawValue, selected: model.mode == mode) { model.changeMode(mode) }
                }
            }
            .disabled(!model.canChangeMode)
            .accessibilityIdentifier("study.mode")
            capsule {
                segment("学习", selected: !model.isImmersive) { model.setImmersive(false) }
                segment("沉浸", selected: model.isImmersive) { model.setImmersive(true) }
            }
            // 拼写始终先答后揭晓，沉浸不能绕过首次答案保护。
            .disabled(model.mode == .spelling)
            .accessibilityIdentifier("study.presentation")
        }
        .studyMeasured("study.modes")
    }

    private func capsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0, content: content)
            .padding(2)
            .background(Tokens.Colors.card, in: Capsule())
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline,
                            weight: selected ? .semibold : .regular)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(selected ? Tokens.Colors.primary : .clear, in: Capsule())
                .foregroundStyle(selected ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var progress: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            // 左边只读已确认评分数，右边读队列剩余数；浏览切词不会改变这两个数字。
            Text("\(model.completedCount)")
                .monospacedDigit()
                .accessibilityLabel("已学 \(model.completedCount) 词")
                .studyMeasured("study.progress.learned")
            ProgressView(value: Double(model.completedCount), total: Double(max(1, model.totalCount)))
                .tint(Tokens.Colors.primary)
                .accessibilityLabel("学习进度")
                .studyMeasured("study.progress.bar")
            Text("\(max(0, model.totalCount - model.completedCount))")
                .monospacedDigit()
                .accessibilityLabel("剩余 \(max(0, model.totalCount - model.completedCount)) 词")
                .studyMeasured("study.progress.remaining")
            scopeMenu
                .studyMeasured("study.progress.scope")
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .accessibilityIdentifier("study.progress")
        .simultaneousGesture(TapGesture().onEnded { dismissKeyboardSignal += 1 })
    }

    private var scopeMenu: some View {
        Menu {
            Picker("学习范围", selection: Binding(get: { model.scope }, set: { scope in
                Task { await model.load(scope: scope) }
            })) {
                ForEach(StudyModel.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .disabled(!model.canReload)
            if let today {
                NavigationLink {
                    WordsHubView(today: today, study: model)
                } label: {
                    Label(LearningHub.words.title, systemImage: "square.grid.2x2")
                }
                .accessibilityIdentifier("home.hub.words")
            }
            Button {
                Task { await model.load(scope: model.scope) }
            } label: {
                Label("刷新卡片与间隔", systemImage: "arrow.clockwise")
            }
            .disabled(!model.canReload)
            if model.lastCompletedCard != nil {
                Button("回看上一词") { showingPreviousCard = true }
            }
            Divider()
            NavigationLink {
                WordbookView(service: model.wordbookService).toolbar(.visible, for: .navigationBar)
            } label: {
                Label("词书", systemImage: "books.vertical")
            }
            .accessibilityIdentifier("study.wordbook")
        } label: {
            HStack(spacing: Tokens.Spacing.xxs) {
                Text(model.scope.rawValue)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: 32)
        }
        .accessibilityIdentifier("study.scope")
    }

    @ViewBuilder private var status: some View {
        if let message = model.errorMessage {
            HStack {
                Button { showingError = true } label: {
                    Label(message, systemImage: "exclamationmark.circle").lineLimit(1)
                }
                .accessibilityIdentifier("study.error")
                Spacer(minLength: 0)
                Button(model.hasPendingReview ? "重试原提交" : "重试") {
                    Task {
                        if model.hasPendingReview { await model.retryReview() }
                        else if model.mode == .spelling, model.firstAnswer != nil {
                            // 已冻结拼写不允许刷新卡片；错误行应重试原判定或纠错，不能调用被锁住的刷新。
                            if model.spellingCheck == nil { await model.checkSpellingAndAdvance() }
                            else { await model.checkCorrection() }
                        } else if model.currentCard != nil { await model.retryCard() }
                        else { await model.load(scope: model.scope) }
                    }
                }
                .disabled(model.isSubmitting || model.isLoading || model.isPreparingCard)
            }
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
        } else if !model.schedulingEnabled {
            Text("自动调度未开启，当前仅可浏览。")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
        }
    }

    @ViewBuilder private func cardContent(size: CGSize) -> some View {
        if let card = model.currentCard {
            Group {
                if model.mode == .spelling {
                    SpellingCardView(model: model, dismissKeyboardSignal: dismissKeyboardSignal, navigate: navigate) {
                        // 旧卡在转场末尾才离开，不能用它的回调覆盖新卡的键盘状态。
                        if model.currentCard?.id == card.id { isSpellingEditing = $0 }
                    }
                } else {
                    StudyFlashcardView(
                        card: card, word: model.word, model: model, width: size.width,
                        isShowingPreviousCard: showingPreviousCard, navigate: navigate
                    )
                }
            }
            .id(card.id)
            .transition(reduceMotion ? .identity : .studyCardTurn(direction: model.navigationDirection))
        } else if model.isLoading {
            ProgressView("正在读取学习队列…")
        } else if model.isComplete {
            VStack(spacing: Tokens.Spacing.sm) {
                Image(systemName: "checkmark.circle").font(.largeTitle)
                Text(model.scope == .due ? "当前没有到期卡片" : "当前队列已完成")
                Text("休息一下，稍后回来巩固记忆。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
            .foregroundStyle(Tokens.Colors.primary)
            .accessibilityIdentifier("study.complete")
        } else if model.hasLoaded {
            Button("读取后续队列") { Task { await model.loadMore() } }
                .buttonStyle(.borderedProminent)
        }
    }

    private func navigate(_ direction: StudySwipeDirection) {
        guard model.canNavigate else { return }
        if direction == .previous, model.currentIndex == 0, model.lastCompletedCard != nil {
            showingPreviousCard = true
        } else {
            Task { await model.navigate(direction) }
        }
    }

    private var helpBubble: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text("左右滑卡或点边缘箭头切词，浏览不计分。")
            Text("学习：点单词和音标听发音，点下半区翻面；背面点卡听音，左上角翻回。")
            Text("沉浸：直接看释义，整卡点按听音。拼写：答对保存后自动下一词，答错看答案再评分。")
            Button("知道了") { showingHelp = false }
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .padding(Tokens.Spacing.md)
        .frame(maxWidth: 280, alignment: .leading)
        .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: Tokens.Radius.bubble))
        .shadow(radius: 4)
        .accessibilityIdentifier("study.help.bubble")
    }
}

/// 切词同时移动与绕 Y 轴转动，制造实体卡片翻入的透视；减少动态效果时调用方直接禁用转场。
private struct StudyCardTurn: ViewModifier {
    let angle: Double
    let offset: CGFloat

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0),
                              perspective: Tokens.Flashcard.perspective)
            .offset(x: offset)
            .opacity(angle == 0 ? 1 : 0)
    }
}

private extension AnyTransition {
    static func studyCardTurn(direction: StudySwipeDirection) -> AnyTransition {
        let sign: Double = direction == .next ? 1 : -1
        let identity = StudyCardTurn(angle: 0, offset: 0)
        return .asymmetric(
            insertion: .modifier(active: StudyCardTurn(angle: sign * -75, offset: CGFloat(sign * 90)), identity: identity),
            removal: .modifier(active: StudyCardTurn(angle: sign * 75, offset: CGFloat(sign * -90)), identity: identity)
        )
    }
}

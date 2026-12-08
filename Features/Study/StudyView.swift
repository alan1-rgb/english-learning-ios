import SwiftUI

/// 根布局已扣除底栏高度；本页只分配剩余安全区，卡片伸缩，评分和导航始终留在屏内。
@MainActor
struct StudyView: View {
    @ObservedObject var model: StudyModel
    @State private var showingPreviousCard = false
    @State private var showingHelp = false
    @State private var showingError = false
    @State private var isSpellingEditing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            VStack(spacing: Tokens.Spacing.xs) {
                // 键盘编辑期间暂收起模式行，为小屏输入和纠错留空间；收键盘即恢复双胶囊。
                if !isSpellingEditing { modePickers }
                progress
                status
                // GeometryReader 只获取中间剩余空间，不按屏宽推算卡高，也不引入滚动手势。
                GeometryReader { geometry in
                    cardContent(size: geometry.size)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
                if model.mode == .flashcard {
                    if model.currentCard != nil {
                        StudyRatingButtons(
                            canRate: model.canRate,
                            intervalText: { model.preview?.intervalText(for: $0) ?? "读取中…" },
                            identifierPrefix: "study", compact: true
                        ) { rating in
                            Task { await model.rate(rating) }
                        }
                    }
                    cardNavigation
                }
            }
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.vertical, Tokens.Spacing.xs)
            .background(Tokens.Colors.background)
            .overlay(alignment: .topTrailing) {
                // 自绘小气泡在 iOS 16 的窄屏也不会被系统自动升级为整屏 sheet。
                if showingHelp { helpBubble.padding(Tokens.Spacing.md) }
            }
            .navigationTitle("学习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .task(id: model.scope) { await model.loadIfNeeded() }
            .sheet(isPresented: $showingPreviousCard) {
                if let card = model.lastCompletedCard {
                    // 已提交的结果可以直接回看；沉浸模式不再隐藏释义。
                    StudyPreviousCardView(card: card)
                }
            }
            .alert("学习提示", isPresented: $showingError) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    private var modePickers: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            // 两组胶囊并排：练习类型与展示方式分开选择，写入仍经过模型的提交锁校验。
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
            // 拼写始终先答后揭晓，不允许“沉浸”绕过首次答案保护；闪卡偏好会保留。
            .disabled(model.mode == .spelling)
            .accessibilityIdentifier("study.presentation")
        }
    }

    private func capsule<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 0, content: content)
            .padding(3)
            .background(Tokens.Colors.card, in: Capsule())
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .fontWeight(selected ? .semibold : .regular)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                .background(selected ? Tokens.Colors.primary : .clear, in: Capsule())
                .foregroundStyle(selected ? Tokens.Colors.onPrimary : Tokens.Colors.textPrimary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var progress: some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            HStack {
                Text("本轮 \(model.completedCount)/\(model.totalCount)")
                    .monospacedDigit()
                    .accessibilityLabel("本轮已完成 \(model.completedCount)，共 \(model.totalCount) 张")
                Spacer()
                Menu {
                    Picker("学习范围", selection: Binding(get: { model.scope }, set: { scope in
                        Task { await model.load(scope: scope) }
                    })) {
                        ForEach(StudyModel.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .disabled(!model.canReload)
                    Button {
                        Task { await model.load(scope: model.scope) }
                    } label: {
                        Label("刷新卡片与间隔", systemImage: "arrow.clockwise")
                    }
                    .disabled(!model.canReload)
                    if model.lastCompletedCard != nil {
                        // 拼写的“下一词”必须保存首次成绩；历史回看单独放菜单，避免变成跳题入口。
                        Button("回看上一词") { showingPreviousCard = true }
                    }
                    Divider()
                    // Wordbook 管理的是词书来源，与 Notebook 生词收藏分开命名，避免两个“生词本”。
                    NavigationLink { WordbookView(service: model.wordbookService) } label: {
                        Label("词书管理", systemImage: "books.vertical")
                    }
                    .accessibilityIdentifier("study.wordbook")
                } label: {
                    Label(model.scope.rawValue, systemImage: "chevron.down")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .accessibilityIdentifier("study.scope")
            }
            ProgressView(value: Double(model.completedCount), total: Double(max(1, model.totalCount)))
                .tint(Tokens.Colors.primary)
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .accessibilityIdentifier("study.progress")
    }

    @ViewBuilder private var status: some View {
        if let message = model.errorMessage {
            HStack {
                // 长错误详情按需打开，避免网络错误把评分区挤到底栏下方。
                Button { showingError = true } label: {
                    Label(message, systemImage: "exclamationmark.circle").lineLimit(1)
                }
                .accessibilityIdentifier("study.error")
                Spacer(minLength: 0)
                Button(model.hasPendingReview ? "重试原提交" : "重试") {
                    Task {
                        if model.hasPendingReview { await model.retryReview() }
                        else if model.currentCard != nil { await model.retryCard() }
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
                    SpellingCardView(model: model) { isSpellingEditing = $0 }
                } else {
                    StudyFlashcardView(
                        card: card, word: model.word, model: model, width: size.width,
                        isShowingPreviousCard: showingPreviousCard, navigate: navigate
                    )
                }
            }
            .id(card.id)
            .transition(reduceMotion ? .identity : .opacity)
            .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: card.id)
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

    private var cardNavigation: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Button { navigate(.previous) } label: {
                Label("上一词", systemImage: "arrow.left")
                    .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(!model.canGoPrevious)
            .accessibilityIdentifier("study.previous")
            Button { navigate(.next) } label: {
                Label("下一词", systemImage: "arrow.right")
                    .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(!model.canGoNext)
            .accessibilityIdentifier("study.next")
        }
        .buttonStyle(.plain)
        .foregroundStyle(Tokens.Colors.primary)
        .accessibilityHint("浏览待学卡，不提交评分；队列开头可回看最近已完成的词")
    }

    private func navigate(_ direction: StudySwipeDirection) {
        guard model.canNavigate else { return }
        if direction == .previous, model.currentIndex == 0, model.lastCompletedCard != nil {
            showingPreviousCard = true
        } else {
            Task { await model.navigate(direction) }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            NavigationLink { GrammarView(service: model.grammarService) } label: {
                Image(systemName: "text.book.closed").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("语法")
            .accessibilityIdentifier("study.grammar")
        }
        ToolbarItemGroup(placement: .navigationBarTrailing) {
            NavigationLink { MatchingView(service: model.matchingService) } label: {
                Image(systemName: "square.grid.2x2").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("配对练习")
            .accessibilityIdentifier("study.matching")
            NavigationLink { NotebookView(service: model.notebookService) } label: {
                Image(systemName: "bookmark").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("生词本")
            .accessibilityIdentifier("study.notebook")
            Button { showingHelp.toggle() } label: {
                Image(systemName: "questionmark.circle").frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel(showingHelp ? "关闭操作说明" : "操作说明")
            .accessibilityIdentifier("study.help")
        }
    }

    private var helpBubble: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text("左右滑卡切词，点卡翻面。浏览不计分。")
            Text("学习：先回忆再翻面。沉浸：直接看释义，进卡自动播放。")
            Text("点音标播放或停止。拼写先检查答案，再保存成绩。")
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

import SwiftUI

/// 今日入口与学习 Tab 观察同一个模型；网络评分在异步任务中进行，界面保持可滚动和可翻面。
@MainActor
struct StudyView: View {
    @ObservedObject var model: StudyModel
    @State private var showingPreviousCard = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: Tokens.Spacing.xl) {
                        // 从学习内容区进入口语任务，复用当前导航栈；不挤占已有工具栏或新增 Tab。
                        NavigationLink {
                            SpeakingTasksView(service: model.speakingTasksService)
                        } label: {
                            Label("口语任务", systemImage: "bubble.left.and.bubble.right")
                                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("study.speakingTasks")
                        // 配对使用学习页现有的导航栈，不增加 Tab，也不清除当前闪卡或待确认的评分。
                        NavigationLink {
                            MatchingView(service: model.matchingService)
                        } label: {
                            Label("配对练习", systemImage: "square.grid.2x2")
                                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                        }
                        .buttonStyle(.bordered)
                        .tint(Tokens.Colors.primary)
                        .accessibilityIdentifier("study.matching")
                        // 统计沿用学习页导航栈，查看概览和预报不会清空卡片或提交尚未确认的评级。
                        NavigationLink {
                            StatisticsView(service: model.statisticsService)
                        } label: {
                            Label("学习统计", systemImage: "chart.bar.xaxis")
                                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                        }
                        .buttonStyle(.bordered)
                        .tint(Tokens.Colors.primary)
                        .accessibilityIdentifier("study.statistics")
                        modePicker
                        scopePicker
                        progress
                        if !model.schedulingEnabled {
                            Text("自动调度尚未开启，当前不能提交评级。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        }
                        if let message = model.errorMessage {
                            errorNotice(message)
                        }
                        ZStack {
                            if let card = model.currentCard {
                                Group {
                                    if model.mode == .spelling {
                                        SpellingCardView(model: model)
                                    } else {
                                        FlashcardView(
                                            card: card, word: model.word, model: model,
                                            width: max(1, geometry.size.width - Tokens.Spacing.xl * 2),
                                            isShowingPreviousCard: showingPreviousCard, navigate: navigate
                                        )
                                    }
                                }
                                .id(card.id)
                                .transition(cardTransition(width: geometry.size.width))
                            }
                        }
                        // 只有 ID 改变才播放滑卡动画；预览和网络状态更新不触发整卡闪烁。
                        .animation(reduceMotion ? nil : Tokens.Motion.flashcard, value: model.currentCard?.id)

                        if model.currentCard != nil {
                            // 沉浸自测时保持答案隐藏，也可按自己的回忆程度选择四档评级。
                            if model.showsRatings { ratings }
                            if model.isPreparingCard {
                                Text("正在读取词条与评分间隔…")
                                    .foregroundStyle(Tokens.Colors.textSecondary)
                            }
                        } else if model.isLoading {
                            ProgressView("正在读取学习队列…")
                        } else if model.isComplete {
                            completion
                        } else if model.hasLoaded {
                            Button("读取后续队列") { Task { await model.loadMore() } }
                                .buttonStyle(.borderedProminent)
                        }
                        if model.mode == .flashcard {
                            cardNavigation
                        } else if model.lastCompletedCard != nil {
                            // 拼写模式保留只读回看，避免浏览入口绕过首次答案的提交保护。
                            previousButton
                        }
                        if !model.hasPendingReview {
                            Button("刷新卡片与间隔") { Task { await model.load(scope: model.scope) } }
                                .disabled(!model.canReload)
                        }
                    }
                    .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                    .padding(Tokens.Spacing.xl)
                    .frame(maxWidth: .infinity)
                }
            }
            .background(Tokens.Colors.background)
            .navigationTitle("学习")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    // 在学习页内推入语法模块，沿用当前导航栈；返回后仍保留原来的卡片状态。
                    NavigationLink {
                        GrammarView(service: model.grammarService)
                    } label: {
                        Label("语法", systemImage: "text.book.closed")
                    }
                    .accessibilityIdentifier("study.grammar")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    // 从学习页推入生词本，返回时保留当前卡片与尚未确认的评分。
                    NavigationLink {
                        WordbookView(service: model.wordbookService)
                    } label: {
                        Label("生词本", systemImage: "books.vertical")
                    }
                    .accessibilityIdentifier("study.wordbook")
                }
            }
            .task(id: model.scope) { await model.loadIfNeeded() }
            .sheet(isPresented: $showingPreviousCard) {
                if let card = model.lastCompletedCard {
                    // 沉浸自测也覆盖已完成词的回看，不能从辅助入口泄露释义。
                    StudyPreviousCardView(card: card, hidesAnswer: model.mode == .flashcard && model.isImmersive)
                }
            }
        }
    }

    private var cardNavigation: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            HStack(spacing: Tokens.Spacing.sm) {
                previousButton
                    .disabled(!model.canGoPrevious)
                Button { navigate(.next) } label: {
                    Label("下一词", systemImage: "arrow.right")
                        .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.borderedProminent)
                .tint(Tokens.Colors.primary)
                .foregroundStyle(Tokens.Colors.onPrimary)
                .disabled(!model.canGoNext)
                .accessibilityHint("浏览下一张待学卡，不提交评分；当前词仍保留在队列")
                .accessibilityIdentifier("study.next")
            }
            if model.currentCard != nil {
                Text("待学卡 \(model.currentIndex + 1) / \(model.cards.count) · 左右滑动或点按钮浏览，不计分")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
        }
    }

    private var previousButton: some View {
        Button {
            if model.mode == .spelling { showingPreviousCard = true }
            else { navigate(.previous) }
        } label: {
            Label("上一词", systemImage: "arrow.left")
                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .buttonStyle(.bordered)
        .tint(Tokens.Colors.primary)
        .accessibilityHint(model.mode == .flashcard && model.currentIndex > 0
                           ? "返回前一张待学卡，不提交评分" : "回看上一词已保存的结果，不会重复计分")
        .accessibilityIdentifier("study.previous")
    }

    private func navigate(_ direction: StudySwipeDirection) {
        guard model.canNavigate else { return }
        if direction == .previous, model.currentIndex == 0, model.lastCompletedCard != nil {
            showingPreviousCard = true
        } else {
            Task { await model.navigate(direction) }
        }
    }

    private var modePicker: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            // Binding 的写入经模型校验；不能让分段控件绕过首次答案及待确认提交的保护。
            Picker("练习模式", selection: Binding(get: { model.mode }, set: model.changeMode)) {
                ForEach(StudyModel.Mode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .disabled(!model.canChangeMode)
            .accessibilityIdentifier("study.mode")
            Text(model.mode == .spelling
                 ? "根据释义输入单词。首次错误记 Again；正确后选择回忆难度。"
                 : (model.isImmersive ? "释义已隐藏，请回忆词义后直接选择记忆程度。"
                    : "点朗读按钮听发音，点内容区翻面，再如实选择记忆程度。"))
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)
        }
    }

    private var scopePicker: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            ForEach(StudyModel.Scope.allCases, id: \.self) { scope in
                Button {
                    Task { await model.load(scope: scope) }
                } label: {
                    Text(scope.rawValue)
                        .padding(Tokens.Spacing.sm)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(scope == model.scope ? Tokens.Colors.onPrimary : Tokens.Colors.primary)
                        .background(scope == model.scope ? Tokens.Colors.primary : Tokens.Colors.card,
                                    in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .disabled(!model.canReload)
                .accessibilityAddTraits(scope == model.scope ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            HStack {
                Text("本轮进度")
                Spacer()
                Text("\(model.completedCount) / \(model.totalCount)")
                    .monospacedDigit()
            }
            ProgressView(value: Double(model.completedCount), total: Double(max(1, model.totalCount)))
                .accessibilityLabel("本轮学习进度")
                .accessibilityValue("已完成 \(model.completedCount)，共 \(model.totalCount) 张")
        }
        .accessibilityIdentifier("study.progress")
    }

    private var ratings: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            // 两列保证小屏幕及辅助功能大字体下仍有足够触摸空间，四个英文评分值保持清晰可见。
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Tokens.Spacing.sm) {
                ForEach(StudyRating.allCases) { rating in
                    Button {
                        Task { await model.rate(rating) }
                    } label: {
                        VStack(spacing: Tokens.Spacing.xxs) {
                            Text(rating.rawValue).fontWeight(.semibold)
                            Text(rating.title)
                            Text(model.preview?.intervalText(for: rating) ?? "正在读取…")
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        }
                        .padding(Tokens.Spacing.sm)
                        .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                        .foregroundStyle(Tokens.Colors.onPrimary)
                        .background(Tokens.Colors.primary,
                                    in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.canRate)
                    .opacity(model.canRate ? 1 : 0.5)
                    .accessibilityIdentifier("study.rating.\(rating.rawValue)")
                }
            }
            if model.isSubmitting {
                Text("正在保存评级…")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
        }
    }

    private func errorNotice(_ message: String) -> some View {
        VStack(spacing: Tokens.Spacing.sm) {
            Text(message).accessibilityIdentifier("study.error")
            if model.hasPendingReview {
                Button("重试原提交") { Task { await model.retryReview() } }
                    .disabled(model.isSubmitting)
            } else if model.currentCard != nil && model.preview == nil {
                Button("重新读取词条与间隔") { Task { await model.retryCard() } }
                    .disabled(!model.canReload)
            }
        }
        .padding(Tokens.Spacing.md)
        .frame(maxWidth: .infinity)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
    }

    private var completion: some View {
        VStack(spacing: Tokens.Spacing.lg) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 48))
                .foregroundStyle(Tokens.Colors.primary)
            Text(model.scope == .due ? "当前没有到期卡片" : "当前队列已完成")
                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
            Text("休息一下，稍后回来巩固记忆。新词也可以从词书中开始。")
                .foregroundStyle(Tokens.Colors.textSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, Tokens.Spacing.xxl)
        .accessibilityIdentifier("study.complete")
    }

    private func cardTransition(width: CGFloat) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let identity = StudyCardSlide(x: 0, y: 0, angle: 0)
        let direction: CGFloat = model.navigationDirection == .next ? 1 : -1
        // 转场方向与浏览方向一致；沿用令牌时长，水平平移是本次交互适配，不宣称为 Figma 实测。
        return .asymmetric(
            insertion: .modifier(active: StudyCardSlide(x: width * direction, y: 0, angle: 0), identity: identity),
            removal: .modifier(active: StudyCardSlide(x: -width * direction, y: 0, angle: 0), identity: identity)
        )
    }
}

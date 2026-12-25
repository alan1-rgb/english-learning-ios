import SwiftUI

/// 生词本的三个页签共享列表模型与发音播放器；列表、详情修改的是同一份单词状态。
/// 页面按原型组织为：顶部分段筛选 -> 词数与闪卡学习分节头 -> 单张分组词卡（或居中空态）-> 底部操作提示。
@MainActor
struct NotebookView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let service: NotebookService
    @StateObject private var model: NotebookModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    /// 控制从右上角搜索图标或空态“去查词”按钮推入查词页。
    @State private var showingSearch = false
    @Namespace private var filterNamespace
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appUndoToast) private var undoToast

    init(service: NotebookService) {
        self.service = service
        _model = StateObject(wrappedValue: NotebookModel(service: service))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(
            service: DictionaryService(client: service.client)
        ))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                // 顶部分段直接放在滚动区顶部，不再套多余的分组卡片外壳。
                filters

                // 分节头紧贴列表内容：左显示词数，右按条件显示“闪卡学习 >”。
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    sectionHeader
                    feedbackBanner
                    wordListContent
                }

                // 底部轻提示与原型一致，居中显示操作指引。
                Text("点单词查看详情，点勾号标记掌握")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textSecondary.color)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, Tokens.Spacing.xxs)
            }
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.md)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .navigationTitle("生词本")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 原型导航栏右上角提供查词入口，点击推入完整查词页。
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    openSearch()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(palette.accentText.color)
                        .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("查词")
                .accessibilityHint("打开查词页搜索单词")
                .accessibilityIdentifier("notebook.search")
            }
        }
        // 每次进入或从子页回到首次任务时读取列表；下拉刷新可主动同步最新收藏与掌握状态。
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
        // iOS 16 上用单个 navigationDestination 承接详情页与查词页，避免同级多个 destination 冲突。
        // 详情页持续观察 model.selectedWord：词被移出当前分类后模型将其置空，导航栈会自动返回列表。
        .navigationDestination(isPresented: pushBinding) {
            if model.selectedWord != nil {
                NotebookWordDetailView(model: model, pronunciation: pronunciation)
            } else if showingSearch {
                DictionaryLookupView(
                    service: DictionaryService(client: service.client),
                    showsTagBrowsing: true
                )
            }
        }
        .onDisappear { pronunciation.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
    }

    /// 统一管理生词本页面的二级推入状态：点词进详情，点搜索进查词。
    private var pushBinding: Binding<Bool> {
        Binding(
            get: { model.selectedWord != nil || showingSearch },
            set: { isPresented in
                if !isPresented {
                    pronunciation.stop()
                    model.selectedWord = nil
                    showingSearch = false
                }
            }
        )
    }

    private func openSearch() {
        pronunciation.stop()
        model.selectedWord = nil
        showingSearch = true
    }

    // 写入后的刷新会先返回分页结果、再结束写入；把写入状态纳入任务身份，解锁时重新检查触底。
    private struct AutomaticLoadIdentity: Equatable {
        let page: NotebookModel.AutomaticPage
        let isMutating: Bool
    }

    /// 三段筛选条（生词 / 错词 / 已掌握）：对齐原型圆角胶囊分段结构，颜色全部取自 Speaker 令牌。
    /// 使用 `matchedGeometryEffect` 配合方案 B `snappy` 弹簧驱动选中底块滑移，并伴随轻选触觉。
    private var filters: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            ForEach(NotebookFilter.allCases) { filter in
                let isSelected = model.filter == filter
                Button {
                    if model.filter != filter {
                        AppHaptics.tap()
                    }
                    pronunciation.stop()
                    Task { await model.select(filter) }
                } label: {
                    Text(filter.title)
                        .designFont(
                            Tokens.Typography.labelSmall.size,
                            relativeTo: .subheadline,
                            weight: isSelected ? .semibold : .regular
                        )
                        .foregroundStyle(isSelected ? palette.textPrimary.color : palette.textSecondary.color)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10, style: Tokens.Radius.cornerStyle)
                                    .fill(palette.background.color)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: Tokens.Radius.cornerStyle)
                                            .strokeBorder(palette.border.color, lineWidth: 1)
                                    )
                                    .matchedGeometryEffect(id: "notebook.filter.selected", in: filterNamespace)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: Tokens.Radius.cornerStyle))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("notebook.filter.\(filter.rawValue)")
            }
        }
        .padding(3)
        .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button, style: Tokens.Radius.cornerStyle))
        .appAnimation(Tokens.Motion.snappy, value: model.filter, reduceMotion: reduceMotion)
        .disabled(model.isMutating)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("notebook.filters")
    }

    /// 单行分节头：左显示词数，右在“生词 / 错词”且非空（或仍有分页）时显示“闪卡学习 >”。
    private var sectionHeader: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            Text(NotebookPresentation.sectionTitle(
                filter: model.filter,
                loadedCount: model.visibleWords.count,
                hasLoaded: model.hasLoaded,
                hasMore: model.nextAfterId != nil
            ))
            .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
            .foregroundStyle(palette.textPrimary.color)

            Spacer(minLength: Tokens.Spacing.xs)

            // 练习按当前整类单词自行取数，不传入列表已加载的几页，避免遗漏尚未翻到的词。
            // “已掌握”没有练习入口，空列表时也按原型隐藏该入口。
            if NotebookPresentation.showsPracticeEntry(
                filter: model.filter,
                loadedCount: model.visibleWords.count,
                hasMore: model.nextAfterId != nil
            ) {
                NavigationLink {
                    NotebookPracticeView(source: model.filter, service: service)
                } label: {
                    HStack(spacing: Tokens.Spacing.xxs) {
                        Text("闪卡学习")
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                    }
                    .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .semibold)
                    .foregroundStyle(model.isMutating ? palette.textSecondary.color : palette.accentText.color)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .contentShape(Rectangle())
                }
                .disabled(model.isMutating)
                .accessibilityHint("使用当前页签的单词开始闪卡学习")
                .accessibilityIdentifier("notebook.practice")
            }
        }
        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
        .padding(.horizontal, 2)
    }

    /// 仅在有操作反馈或发音回落提示时占位渲染，平时不增加多余垂直空白。
    @ViewBuilder
    private var feedbackBanner: some View {
        if model.notice != nil || model.mutationError != nil || (model.requiresRefresh && !model.isLoading) || pronunciation.notice != nil {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                NotebookMutationFeedback(model: model)
                if let notice = pronunciation.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .speakerCard()
        }
    }

    /// 列表主体：单词分组卡片、居中空状态、触底自动分页占位行与错误重试卡片。
    @ViewBuilder
    private var wordListContent: some View {
        if !model.visibleWords.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(model.visibleWords.enumerated()), id: \.element.id) { index, word in
                    row(word)
                    if index < model.visibleWords.count - 1 {
                        Rectangle()
                            .fill(palette.border.color)
                            .frame(height: 1)
                            .padding(.horizontal, Tokens.Spacing.sm)
                    }
                }
            }
            .background(palette.card.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.card, style: Tokens.Radius.cornerStyle))
        }

        if model.hasLoaded && model.visibleWords.isEmpty && model.nextAfterId == nil && !model.isLoading && model.errorMessage == nil {
            emptyStateCard
        }

        if let page = model.automaticPage {
            // 底部占位行也覆盖“空页仍有游标”，无需依赖最后一个单词出现。
            // 加载期间保持同一个视图身份，避免移除占位行取消它自己发起的请求。
            ProgressView("正在加载单词…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, Tokens.Spacing.sm)
                .task(id: AutomaticLoadIdentity(page: page, isMutating: model.isMutating)) {
                    await model.loadAutomatically(page)
                }
                .accessibilityIdentifier("notebook.pagination")
        } else if model.isLoading {
            if model.words.isEmpty {
                AppStateView.loading(message: "正在加载单词…")
            } else {
                ProgressView("正在加载单词…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Tokens.Spacing.md)
            }
        }

        if let message = model.errorMessage {
            AppStateView.error(
                title: "生词本加载失败",
                message: message,
                actionTitle: "重试加载",
                isRetrying: model.isMutating,
                compact: !model.words.isEmpty
            ) {
                Task { await model.retry() }
            }
        }
    }

    /// 居中空状态卡片：复用全站统一 AppStateView，保留 60×60 浅蓝图标块与 230pt 最小高度。
    private var emptyStateCard: some View {
        AppStateView.empty(
            symbol: "bookmark",
            title: "这里还没有单词",
            message: NotebookPresentation.emptySubtitle(for: model.filter),
            actionTitle: "去查词",
            actionIdentifier: "notebook.empty.search"
        ) {
            openSearch()
        }
        .accessibilityIdentifier("notebook.empty")
    }

    private func row(_ word: NotebookWord) -> some View {
        // 辅助功能的大字号把操作移到下一排，给单词和释义留出完整宽度；普通字号保持紧凑横排。
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    wordContent(word)
                    wordControls(word)
                }
            } else {
                HStack(alignment: .center, spacing: 0) {
                    wordContent(word)
                    wordControls(word)
                }
            }
        }
        .frame(minHeight: 60)
        .padding(.vertical, Tokens.Spacing.xs)
        .padding(.leading, Tokens.Spacing.sm)
        .padding(.trailing, Tokens.Spacing.xs)
        // 右侧按原型收口为 2 个图标；取消收藏等次要快捷操作通过长按菜单和详情右上角继续保留。
        .contextMenu {
            Button {
                handleFavoriteToggle(word)
            } label: {
                Label(
                    word.favorite ? "取消收藏" : "加入生词本",
                    systemImage: word.favorite ? "bookmark.slash" : "bookmark"
                )
            }
            .disabled(!model.canMutate)

            if word.status != .mastered {
                Button {
                    AppHaptics.light()
                    Task { await model.perform(.master, word: word) }
                } label: {
                    Label("标记掌握", systemImage: "checkmark")
                }
                .disabled(!model.canMutate)
            }
        }
    }

    /// 处理长按菜单中的收藏/移出生词本操作：
    /// 取消收藏属于可逆移除动作，接入 5 秒 AppUndoToast 延迟提交；加入收藏直接提交并伴随轻触觉。
    private func handleFavoriteToggle(_ word: NotebookWord) {
        if word.favorite, let undoToast, let staged = model.stageRemoval(wordID: word.id) {
            undoToast.showUndo("已移出生词本「\(staged.word)」") {
                model.undoStagedRemoval(wordID: staged.id)
            } onCommit: {
                Task { @MainActor in
                    let ok = await model.commitStagedRemoval(action: .unfavorite, word: staged)
                    if !ok {
                        undoToast.showError(model.mutationError ?? "移出生词本失败，已恢复列表。")
                    }
                }
            }
            return
        }
        AppHaptics.light()
        Task { await model.perform(word.favorite ? .unfavorite : .favorite, word: word) }
    }

    private func wordContent(_ word: NotebookWord) -> some View {
        Button {
            pronunciation.stop()
            showingSearch = false
            model.selectedWord = word
        } label: {
            // 普通字号把单词与音标放在同一行；长词或辅助字号放不下时自动改成上下排，避免截断。
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                if let formatted = NotebookPresentation.formattedPhonetic(word.phonetic) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                            wordTitle(word)
                                .fixedSize()
                            phoneticLabel(formatted)
                                .fixedSize()
                        }
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                            wordTitle(word)
                            phoneticLabel(formatted)
                        }
                    }
                } else {
                    // 音标缺失时直接省略，不再显示“暂无音标”占用宝贵的单行宽度。
                    wordTitle(word)
                }

                Text(word.summary)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)

                if model.mutatingWordId == word.id {
                    ProgressView()
                        .accessibilityLabel("正在保存 \(word.word)")
                }
            }
            .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(word.word)，\(word.summary)")
        .accessibilityHint("打开单词详情，查看音标、释义与词形变化")
        .accessibilityIdentifier("notebook.word.\(word.id)")
    }

    private func wordTitle(_ word: NotebookWord) -> some View {
        Text(word.word)
            .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .bold)
            .foregroundStyle(palette.textPrimary.color)
    }

    private func phoneticLabel(_ text: String) -> some View {
        Text(text)
            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
            .foregroundStyle(palette.textSecondary.color)
    }

    /// 列表行右侧按原型仅保留 2 个 44×44 图标按钮：发音（主蓝色）+ 掌握（未掌握次色 / 已掌握成功绿）。
    private func wordControls(_ word: NotebookWord) -> some View {
        HStack(spacing: 0) {
            NotebookPronunciationButton(
                word: word,
                pronunciation: pronunciation,
                preferences: session.readingPreferences,
                identifierPrefix: "notebook"
            )
            NotebookMasterButton(
                word: word,
                model: model,
                identifierPrefix: "notebook"
            )
        }
    }
}

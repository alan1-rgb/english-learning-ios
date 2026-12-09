import SwiftUI

/// 生词本的三个页签共享列表模型与发音播放器；列表、详情修改的是同一份单词状态。
@MainActor
struct NotebookView: View {
    let service: NotebookService
    @StateObject private var model: NotebookModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(service: NotebookService) {
        self.service = service
        _model = StateObject(wrappedValue: NotebookModel(service: service))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(
            service: DictionaryService(client: service.client)
        ))
    }

    var body: some View {
        List {
            Section {
                filters
                // 练习按当前整类单词自行取数，不传入列表已加载的几页，避免遗漏尚未翻到的词。
                // “已掌握”没有练习入口，也不偷偷切换成“生词”来生成闪卡。
                if model.filter.supportsPractice {
                    NavigationLink {
                        NotebookPracticeView(source: model.filter, service: service)
                    } label: {
                        Label("生成闪卡学习", systemImage: "rectangle.on.rectangle")
                            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    }
                    .disabled(model.isMutating)
                    .accessibilityHint("使用当前页签的单词开始闪卡学习")
                    .accessibilityIdentifier("notebook.practice")
                }
            }
            .listRowBackground(Tokens.Colors.card)

            Section {
                NotebookMutationFeedback(model: model)
                if let notice = pronunciation.notice {
                    Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textTertiary)
                }
                ForEach(model.words) { word in row(word) }
                if model.hasLoaded && model.words.isEmpty && model.nextAfterId == nil && !model.isLoading && model.errorMessage == nil {
                    Text("「\(model.filter.title)」暂无单词。")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .accessibilityIdentifier("notebook.empty")
                }
                if let page = model.automaticPage {
                    // 底部占位行也覆盖“空页仍有游标”，无需依赖最后一个单词出现。
                    // 加载期间保持同一个视图身份，避免移除占位行取消它自己发起的请求。
                    ProgressView("正在加载单词…")
                        .frame(maxWidth: .infinity)
                        .task(id: AutomaticLoadIdentity(page: page, isMutating: model.isMutating)) {
                            await model.loadAutomatically(page)
                        }
                        .accessibilityIdentifier("notebook.pagination")
                } else if model.isLoading {
                    ProgressView("正在加载单词…")
                }
                if let message = model.errorMessage {
                    Text(message).foregroundStyle(Tokens.Colors.error)
                    Button("重试加载") { Task { await model.retry() } }
                        .disabled(model.isMutating)
                }
            } header: {
                Text(model.filter.title)
            } footer: {
                Text("点按单词查看详情，左滑可取消收藏或标记掌握。")
            }
            .listRowBackground(Tokens.Colors.card)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .navigationTitle("生词本")
        .navigationBarTitleDisplayMode(.inline)
        // 每次从练习页返回都重新读取列表，带回练习期间改变的收藏与掌握状态。
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
        .sheet(item: $model.selectedWord, onDismiss: { pronunciation.stop() }) { _ in
            // sheet 的参数只是打开时的快照。详情持续观察 model.selectedWord，
            // 在当前分类内同步操作结果，模型将 selectedWord 置空时则自动收起。
            NotebookWordDetailView(model: model, pronunciation: pronunciation)
                .presentationDetents([.fraction(0.7), .large])
                .presentationDragIndicator(.visible)
        }
        .onDisappear { pronunciation.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
    }

    // 写入后的刷新会先返回分页结果、再结束写入；把写入状态纳入任务身份，解锁时重新检查触底。
    private struct AutomaticLoadIdentity: Equatable {
        let page: NotebookModel.AutomaticPage
        let isMutating: Bool
    }

    private var filters: some View {
        // 原生分段控件提供连续的选择区域和系统辅助功能；模型仍统一处理异步切换与写入锁。
        Picker("单词分类", selection: Binding(get: { model.filter }, set: { filter in
            pronunciation.stop()
            Task { await model.select(filter) }
        })) {
            ForEach(NotebookFilter.allCases) { filter in
                Text(filter.title).tag(filter)
                    .accessibilityIdentifier("notebook.filter.\(filter.rawValue)")
            }
        }
        .pickerStyle(.segmented)
        .disabled(model.isMutating)
        .accessibilityIdentifier("notebook.filters")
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
                HStack(spacing: Tokens.Spacing.xs) {
                    wordContent(word)
                    wordControls(word)
                }
            }
        }
        // 上下只留 8 点内边距，常规单词保持两行；高度随长释义和辅助字号自然增长。
        .listRowInsets(EdgeInsets(top: Tokens.Spacing.xs, leading: Tokens.Spacing.md,
                                  bottom: Tokens.Spacing.xs, trailing: Tokens.Spacing.xs))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // 取消收藏只对已收藏单词出现；完整滑动不直接执行，减少浏览时误操作。
            if word.favorite {
                Button {
                    Task { await model.perform(.unfavorite, word: word) }
                } label: {
                    Label("取消收藏", systemImage: "bookmark.slash")
                }
                .tint(Tokens.Colors.textSecondary)
                .disabled(!model.canMutate)
                .accessibilityLabel("取消收藏 \(word.word)")
                .accessibilityHint("取消这个单词的收藏")
                .accessibilityIdentifier("notebook.swipe.unfavorite.\(word.id)")
            }
            Button {
                Task { await model.perform(.master, word: word) }
            } label: {
                Label("标记掌握", systemImage: "checkmark")
            }
            .tint(Tokens.Colors.primary)
            .disabled(!model.canMutate || word.status == .mastered)
            .accessibilityLabel(word.status == .mastered ? "\(word.word) 已掌握" : "标记掌握 \(word.word)")
            .accessibilityHint("将这个单词移至已掌握")
            .accessibilityIdentifier("notebook.swipe.master.\(word.id)")
        }
    }

    private func wordContent(_ word: NotebookWord) -> some View {
        Button {
            pronunciation.stop()
            model.selectedWord = word
        } label: {
            // 普通字号把单词与音标放在同一行；长词或辅助字号放不下时自动改成上下排，避免截断。
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xxs) {
                        Text(word.word).font(.headline).fixedSize()
                        phonetic(word).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(word.word).font(.headline)
                        phonetic(word)
                    }
                }
                Text(word.summary)
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                if model.mutatingWordId == word.id {
                    ProgressView().accessibilityLabel("正在保存 \(word.word)")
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

    // 仅减小可见字号，不缩小右侧按钮的 44 点触摸范围；深浅外观均使用语义令牌。
    private func phonetic(_ word: NotebookWord) -> some View {
        Text(StudyText.readable(word.phonetic) ?? "暂无音标")
            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .caption)
            .foregroundStyle(Tokens.Colors.textTertiary)
    }

    private func wordControls(_ word: NotebookWord) -> some View {
        HStack(spacing: 0) {
            NotebookPronunciationButton(word: word, pronunciation: pronunciation,
                                        preferences: session.readingPreferences, identifierPrefix: "notebook")
            NotebookWordActions(word: word, model: model, identifierPrefix: "notebook")
        }
    }
}

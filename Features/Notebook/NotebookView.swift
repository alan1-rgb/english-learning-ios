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
                if model.isLoading {
                    ProgressView("正在加载单词…")
                } else if let message = model.errorMessage {
                    Text(message).foregroundStyle(Tokens.Colors.error)
                    Button("重试加载") { Task { await model.retry() } }
                        .disabled(model.isMutating)
                } else if model.nextAfterId != nil {
                    // 显式加载更多也能处理“空页但仍有游标”，不依赖最后一行是否出现在屏幕上。
                    Button("加载更多") { Task { await model.loadMore() } }
                        .disabled(model.isMutating || model.requiresRefresh)
                        .accessibilityIdentifier("notebook.loadMore")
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

    private var filters: some View {
        // 三个等宽页签只显示标题；这里不展示计数，因为旧计数不能代表合并后的生词范围。
        HStack(spacing: Tokens.Spacing.xs) {
            ForEach(NotebookFilter.allCases) { filter in
                Button {
                    pronunciation.stop()
                    Task { await model.select(filter) }
                } label: {
                    Text(filter.title)
                        .font(.subheadline)
                        .padding(.vertical, Tokens.Spacing.sm)
                        .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                        .foregroundStyle(model.filter == filter ? Tokens.Colors.onPrimary : Tokens.Colors.primary)
                        .background(model.filter == filter ? Tokens.Colors.primary : Tokens.Colors.surfaceBlue,
                                    in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .buttonStyle(.plain)
                .disabled(model.isMutating)
                .accessibilityLabel(filter.title)
                .accessibilityHint("显示\(filter.title)单词")
                .accessibilityAddTraits(model.filter == filter ? .isSelected : [])
                .accessibilityIdentifier("notebook.filter.\(filter.rawValue)")
            }
        }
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
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text(word.word).font(.headline)
                Text(StudyText.readable(word.phonetic) ?? "暂无音标")
                    .font(.subheadline).foregroundStyle(Tokens.Colors.textTertiary)
                Text(word.summary).font(.body).lineLimit(2)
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

    private func wordControls(_ word: NotebookWord) -> some View {
        HStack(spacing: 0) {
            NotebookPronunciationButton(word: word, pronunciation: pronunciation,
                                        preferences: session.readingPreferences, identifierPrefix: "notebook")
            NotebookWordActions(word: word, model: model, identifierPrefix: "notebook")
        }
    }
}

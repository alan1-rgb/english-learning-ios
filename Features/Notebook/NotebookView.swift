import SwiftUI

/// 学习 Tab 内的笔记本入口页；四类筛选共享一个列表模型和一个发音播放器。
@MainActor
struct NotebookView: View {
    let service: NotebookService
    @StateObject private var model: NotebookModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase
    @State private var speakingWordID: String?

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
                if let message = model.countsError {
                    Text(message).font(.footnote).foregroundStyle(Tokens.Colors.error)
                    Button("重试计数") { Task { await model.refreshCounts() } }
                        .disabled(model.isLoadingCounts || model.isMutating)
                }
            }
            Section {
                NavigationLink {
                    NotebookPracticeView(source: model.filter.supportsPractice ? model.filter : .favorite, service: service)
                } label: {
                    Label("生词闪卡练习", systemImage: "rectangle.on.rectangle")
                }
                .accessibilityIdentifier("notebook.practice")
                Text("按收藏或错词练习，不改变学习排期。")
                    .font(.footnote).foregroundStyle(Tokens.Colors.textTertiary)
            }
            Section {
                if let notice = model.notice {
                    Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.primary)
                }
                if let message = model.mutationError {
                    Text(message).font(.footnote).foregroundStyle(Tokens.Colors.error)
                }
                if model.requiresRefresh && !model.isLoading {
                    Button("刷新最新状态") { Task { await model.refresh() } }
                        .disabled(model.isMutating)
                }
                if let notice = pronunciation.notice {
                    Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textTertiary)
                }
                if pronunciation.isBusy {
                    Button {
                        pronunciation.stop()
                    } label: {
                        Label(pronunciation.isPlaying ? "停止发音" : "取消加载发音", systemImage: "stop.fill")
                    }
                }
                ForEach(model.words) { word in row(word) }
                if model.hasLoaded && model.words.isEmpty && !model.isLoading && model.errorMessage == nil {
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
                    // 显式加载更多也能处理“空页但仍有游标”，不会依赖最后一行是否出现在屏幕上。
                    Button("加载更多") { Task { await model.loadMore() } }
                        .disabled(model.isMutating || model.requiresRefresh)
                        .accessibilityIdentifier("notebook.loadMore")
                }
            } header: {
                Text(model.filter.title)
            } footer: {
                Text("点按词行朗读；通过右侧菜单管理单词。")
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .navigationTitle("笔记本")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadIfNeeded() }
        .refreshable { await model.refresh() }
        .onDisappear { pronunciation.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
    }

    private var filters: some View {
        // 两列可完整展示中文标题和大计数，避免四段 Picker 在小屏幕截断“生词收藏”。
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: Tokens.Spacing.sm) {
            ForEach(NotebookFilter.allCases) { filter in
                Button {
                    pronunciation.stop()
                    Task { await model.select(filter) }
                } label: {
                    HStack {
                        Text(filter.title)
                        Spacer(minLength: Tokens.Spacing.xxs)
                        Text(model.counts.map { String($0[filter]) } ?? "—")
                            .monospacedDigit()
                            .padding(.horizontal, Tokens.Spacing.xs)
                            .background(Tokens.Colors.background.opacity(0.18), in: Capsule())
                    }
                    .font(.subheadline)
                    .padding(Tokens.Spacing.sm)
                    .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                    .foregroundStyle(model.filter == filter ? Tokens.Colors.onPrimary : Tokens.Colors.primary)
                    .background(model.filter == filter ? Tokens.Colors.primary : Tokens.Colors.surfaceBlue,
                                in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .buttonStyle(.plain)
                .disabled(model.isMutating)
                .accessibilityAddTraits(model.filter == filter ? .isSelected : [])
                .accessibilityIdentifier("notebook.filter.\(filter.rawValue)")
            }
        }
        .listRowBackground(Tokens.Colors.card)
    }

    private func row(_ word: NotebookWord) -> some View {
        HStack(spacing: Tokens.Spacing.sm) {
            Button {
                speakingWordID = word.id
                pronunciation.play(word: word.dictionaryWord, accent: session.readingPreferences.pronunciationAccent)
            } label: {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    HStack {
                        Text(word.word).font(.headline)
                        if speakingWordID == word.id && pronunciation.isBusy {
                            Image(systemName: "speaker.wave.2.fill").foregroundStyle(Tokens.Colors.primary)
                        }
                    }
                    Text(StudyText.readable(word.phonetic) ?? "暂无音标")
                        .font(.subheadline).foregroundStyle(Tokens.Colors.textTertiary)
                    Text(word.summary).font(.body)
                }
                .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("朗读 \(word.word)")
            .accessibilityIdentifier("notebook.word.\(word.id)")
            Menu {
                ForEach(NotebookAction.allCases, id: \.self) { action in
                    if action.isAvailable(for: word) {
                        Button(action.title) {
                            Task { await model.perform(action, word: word) }
                        }
                    }
                }
            } label: {
                if model.mutatingWordId == word.id {
                    ProgressView()
                } else {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                }
            }
            .disabled(!model.canMutate)
            .accessibilityLabel("管理 \(word.word)")
        }
        .listRowBackground(Tokens.Colors.card)
    }
}

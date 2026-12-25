import SwiftUI

/// 整类闪卡复用 Study 卡片与四档按钮；轻松交给生词本状态接口，其余档仅推进本轮。
@MainActor
struct NotebookPracticeView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @StateObject private var model: NotebookPracticeModel
    @StateObject private var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase

    init(source: NotebookFilter, service: NotebookService) {
        _model = StateObject(wrappedValue: NotebookPracticeModel(source: source, service: service))
        _pronunciation = StateObject(wrappedValue: DictionaryPronunciationModel(
            service: DictionaryService(client: service.client)
        ))
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: Tokens.Spacing.lg) {
                    Picker("练习来源", selection: Binding(get: { model.source }, set: { source in
                        pronunciation.stop()
                        Task { await model.restart(source: source) }
                    })) {
                        Text("生词").tag(NotebookFilter.favorite)
                        Text("错词").tag(NotebookFilter.mistaken)
                    }
                    .pickerStyle(.segmented)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("notebook.practice.source")
                    Text("练习本类全部单词，选择轻松后移入已掌握。")
                        .font(.subheadline).foregroundStyle(palette.textSecondary.color)
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text("已完成 \(model.completedCount) / 已加载 \(model.totalCount) 词")
                            .monospacedDigit()
                        ProgressView(value: Double(model.completedCount), total: Double(max(1, model.totalCount)))
                            .accessibilityLabel("本轮练习进度")
                    }
                    if let word = model.currentWord {
                        FlashcardView(
                            card: word.studyCard, word: word.studyWord, isFlipped: model.isFlipped,
                            width: max(1, geometry.size.width - Tokens.Spacing.xl * 2),
                            flip: model.flip, usesPlainSurface: true
                        )
                        .id(model.presentationID)
                        DictionaryPronunciationControls(
                            word: word.dictionaryWord, model: pronunciation, preferences: session.readingPreferences
                        )
                    } else if model.isComplete {
                        VStack(spacing: Tokens.Spacing.md) {
                            Image(systemName: "checkmark.circle").font(.largeTitle)
                                .foregroundStyle(palette.accentText.color)
                            Text(model.totalCount == 0 ? "这个来源暂无单词" : "本轮练习完成")
                                .font(.title2)
                            Text("学习排期保持不变。")
                            Button("重新练习") { Task { await model.restart(source: model.source) } }
                                .buttonStyle(.borderedProminent)
                        }
                        .accessibilityIdentifier("notebook.practice.complete")
                    }
                    // 写入失败与分页失败使用不同重试入口：前者必须重新取权威状态，不能盲目重放评分。
                    if model.isSaving {
                        ProgressView("正在标记掌握…")
                    }
                    if let message = model.masteryError {
                        Text(message).foregroundStyle(palette.error.color)
                        Button("刷新本类闪卡") { Task { await model.restart(source: model.source) } }
                            .accessibilityIdentifier("notebook.practice.refreshMastery")
                    }
                    if let message = model.errorMessage {
                        Text(message).foregroundStyle(palette.error.color)
                        Button("重试加载练习词条") { Task { await model.loadMore() } }
                    } else if model.isLoading {
                        ProgressView("正在读取练习词条…")
                    } else if model.queue.isEmpty && model.nextAfterId != nil {
                        // 服务端可能返回空页与非空游标；提供可见入口继续，不误显示完成。
                        Button("继续加载词条") { Task { await model.loadMore() } }
                    }
                }
                .padding(Tokens.Spacing.xl)
                .frame(maxWidth: .infinity)
            }
        }
        // 卡片用 Speaker 的白色 background；外层用 card 衬底，在深色模式也保持层次。
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.currentWord != nil {
                VStack(spacing: Tokens.Spacing.xs) {
                    Text(model.isFlipped ? "间隔仅适用于本轮练习" : "翻面后选择回忆难度")
                        .font(.caption).foregroundStyle(palette.textSecondary.color)
                    StudyRatingButtons(
                        canRate: model.canRate, intervalText: model.intervalText,
                        identifierPrefix: "notebook.practice"
                    ) { rating in
                        pronunciation.stop()
                        Task { await model.rate(rating) }
                    }
                }
                .padding(Tokens.Spacing.md)
                .background(palette.background.color)
            }
        }
        .navigationTitle("闪卡学习")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadIfNeeded() }
        .task(id: [model.presentationID, model.pageID]) {
            // 最后一张完成后取下一页；空页也会改变 pageID，从而继续到真正的末尾。
            // 错误时停止自动请求，只由明确的重试按钮恢复，避免网络失败循环。
            if model.queue.isEmpty && model.hasLoaded && model.errorMessage == nil { await model.loadMore() }
        }
        .onDisappear {
            pronunciation.stop()
            model.cancel()
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
    }
}

import SwiftUI

/// 生词详情不创建第二个列表模型或播放器，书签与掌握按钮会立即跟随列表的权威状态变化。
@MainActor
struct NotebookWordDetailView: View {
    @ObservedObject var model: NotebookModel
    @ObservedObject var pronunciation: DictionaryPronunciationModel
    @EnvironmentObject private var session: AuthSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            List {
                // 必须读取可观察模型中的当前值，而非 sheet 打开时传入的单词副本。
                // 仍在当前分类时同步新状态；移出分类时由模型置空 selectedWord，系统自动收起弹层。
                if let word = model.selectedWord {
                    Section {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                            Text(word.word)
                                .font(.largeTitle.weight(.semibold))
                                .textSelection(.enabled)
                            HStack(spacing: Tokens.Spacing.sm) {
                                Text(StudyText.readable(word.phonetic) ?? "暂无音标")
                                    .foregroundStyle(Tokens.Colors.textSecondary)
                                    .textSelection(.enabled)
                                NotebookPronunciationButton(
                                    word: word, pronunciation: pronunciation,
                                    preferences: session.readingPreferences, identifierPrefix: "notebook.detail"
                                )
                            }
                            NotebookWordActions(word: word, model: model, identifierPrefix: "notebook.detail")
                            if model.mutatingWordId == word.id {
                                ProgressView("正在保存…")
                            }
                        }
                        NotebookMutationFeedback(model: model)
                        if model.isLoading {
                            ProgressView("正在更新单词…")
                        }
                        if let notice = pronunciation.notice {
                            Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textSecondary)
                        }
                    }
                    .listRowBackground(Tokens.Colors.card)
                    // 释义、词形与词条信息沿用词典排版，避免两处对同一字段作出不同解释。
                    DictionaryWordContent(word: word.dictionaryWord)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Tokens.Colors.background)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .tint(Tokens.Colors.primary)
            .navigationTitle("单词详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NotebookIconButton(symbol: "xmark", label: "关闭单词详情", hint: "返回生词本列表",
                                       identifier: "notebook.detail.close") {
                        pronunciation.stop()
                        dismiss()
                    }
                }
            }
        }
        .accessibilityIdentifier("notebook.detail")
        // 下拉关闭、切换页面、系统退后台都可能绕过关闭按钮，必须同时处理这些退出路径。
        .onDisappear { pronunciation.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
    }
}

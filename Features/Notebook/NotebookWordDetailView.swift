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
            // 与词典详情共用 8 点区块间距，不再受分组 List 的大段留白和默认行高影响。
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    // 必须读取当前模型，而不是打开 sheet 时的副本，收藏和掌握才会立即同步。
                    if let word = model.selectedWord {
                        CompactWordDetailHeader(word: word.word, phonetic: word.phonetic) {
                            NotebookPronunciationButton(
                                word: word, pronunciation: pronunciation,
                                preferences: session.readingPreferences, identifierPrefix: "notebook.detail"
                            )
                            NotebookWordActions(word: word, model: model, identifierPrefix: "notebook.detail")
                        }
                        if model.mutatingWordId == word.id { ProgressView("正在保存…") }
                        NotebookMutationFeedback(model: model)
                        if model.isLoading { ProgressView("正在更新单词…") }
                        if let notice = pronunciation.notice {
                            Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textTertiary)
                        }
                        // 两处详情共用内容组件，中文/英文释义、词形及未知原始数据全部保留。
                        DictionaryWordContent(word: word.dictionaryWord)
                    }
                }
                .padding(Tokens.Spacing.md)
            }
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

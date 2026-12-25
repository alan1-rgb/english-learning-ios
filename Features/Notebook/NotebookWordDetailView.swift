import SwiftUI

/// 生词详情不创建第二个列表模型或播放器，书签与掌握按钮会立即跟随列表的权威状态变化。
/// 由 NotebookView 所在 NavigationStack 直接 push 推入，不再嵌套内层 NavigationStack。
@MainActor
struct NotebookWordDetailView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: NotebookModel
    @ObservedObject var pronunciation: DictionaryPronunciationModel
    /// 词条元数据卡片默认折叠，保持首屏聚焦在词头、音标和释义上。
    @State private var showsMetadata = false
    @EnvironmentObject private var session: AuthSession
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            // 与词典单词详情页统一：块间距 12pt，顶部 8pt，底部 32pt 呼吸空间，避免底部按钮紧贴 Tab 栏。
            VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                // 必须持续读取 model.selectedWord，而不是推入时的快照，收藏和掌握才会实时同步。
                if let word = model.selectedWord {
                    let dictionaryWord = word.dictionaryWord

                    // 首屏主卡复用 P2 单词详情主卡：大号词头 + 整行可点音标发音 + 中文核心释义。
                    WordDetailPrimaryCard(
                        word: dictionaryWord,
                        isSpeaking: pronunciation.isBusy,
                        onPronounce: { togglePronunciation(dictionaryWord) }
                    )

                    detailFeedback(for: word)

                    // 卡外分节“英文释义”，与 P2 单词详情和原型完全一致。
                    if !dictionaryWord.definitionLines.isEmpty {
                        WordDetailSection(title: "英文释义") {
                            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                                ForEach(Array(dictionaryWord.definitionLines.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .textSelection(.enabled)
                                }
                            }
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(palette.textPrimary.color)
                        }
                    }

                    // 词形变化默认折叠，点击展开后显示已解析词形与原始词形数据。
                    if let exchange = DictionaryText.readable(dictionaryWord.exchange) {
                        WordDetailFormsCard(forms: dictionaryWord.forms, rawExchange: exchange)
                    }

                    // 词条元数据默认折叠收拢，保留全部服务端字段又不打断首屏阅读。
                    DisclosureGroup("词条信息", isExpanded: $showsMetadata) {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            ForEach(dictionaryWord.metadata) { field in
                                HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                                    Text(field.title)
                                        .font(.caption)
                                        .foregroundStyle(palette.textSecondary.color)
                                    Text(field.value)
                                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                                        .foregroundStyle(palette.textPrimary.color)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .padding(.top, Tokens.Spacing.xs)
                    }
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                    .foregroundStyle(palette.textPrimary.color)
                    .speakerCard()
                    .accessibilityIdentifier("notebook.detail.metadata")

                    // 底部全宽次按钮：沿用后端单向掌握协议，已掌握后禁用避免重复提交。
                    masterButton(for: word)
                }
            }
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.xxl)
        }
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .navigationTitle("单词详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // 按原型将收藏书签按钮放在导航栏右上角，直接复用生词本模型的收藏状态。
            ToolbarItem(placement: .navigationBarTrailing) {
                if let word = model.selectedWord {
                    NotebookFavoriteButton(
                        word: word,
                        model: model,
                        identifierPrefix: "notebook.detail"
                    )
                }
            }
        }
        .accessibilityIdentifier("notebook.detail")
        // 返回列表、切换页面或退到后台时停止朗读，避免音频在后台继续播放。
        .onDisappear { pronunciation.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { pronunciation.stop() }
        }
        .onChange(of: session.readingPreferences.pronunciationAccent) { _ in pronunciation.stop() }
    }

    private func togglePronunciation(_ word: DictionaryWord) {
        if pronunciation.isBusy {
            pronunciation.stop()
        } else {
            pronunciation.play(word: word, accent: session.readingPreferences.pronunciationAccent)
        }
    }

    @ViewBuilder
    private func detailFeedback(for word: NotebookWord) -> some View {
        let hasFeedback = model.mutatingWordId == word.id
            || model.isLoading
            || model.notice != nil
            || model.mutationError != nil
            || (model.requiresRefresh && !model.isLoading)
            || pronunciation.notice != nil

        if hasFeedback {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                if model.mutatingWordId == word.id {
                    ProgressView("正在保存…")
                }
                NotebookMutationFeedback(model: model)
                if model.isLoading {
                    ProgressView("正在更新单词…")
                }
                if let notice = pronunciation.notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }
            }
        }
    }

    private func masterButton(for word: NotebookWord) -> some View {
        let isMastered = word.status == .mastered
        return Button {
            AppHaptics.light()
            Task { await model.perform(.master, word: word) }
        } label: {
            Label(
                isMastered ? "已掌握" : "标记为已掌握",
                systemImage: isMastered ? "checkmark.circle.fill" : "checkmark"
            )
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.appSecondary)
        .disabled(!model.canMutate || isMastered)
        .accessibilityLabel(isMastered ? "\(word.word) 已掌握" : "标记为已掌握")
        .accessibilityHint("将这个单词移至已掌握")
        .accessibilityValue(isMastered ? "已掌握" : "未掌握")
        .accessibilityIdentifier("notebook.detail.master.\(word.id)")
    }
}

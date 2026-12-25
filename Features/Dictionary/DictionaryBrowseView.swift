import SwiftUI

/// 标签列表和“浏览全部”共用此页；每个导航目标固定自己的标签与分页状态。
@MainActor
struct DictionaryBrowseView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let service: DictionaryService
    @StateObject private var model: DictionaryBrowseModel
    @State private var actionTask: Task<Void, Never>?

    init(tag: String?, service: DictionaryService) {
        self.service = service
        _model = StateObject(wrappedValue: DictionaryBrowseModel(tag: tag, fetch: service.browse))
    }

    var body: some View {
        List {
            Section {
                ForEach(model.words) { word in
                    NavigationLink {
                        // 只传服务端词条 ID，复用详情查询、收藏/加入词书、真人发音和 TTS 回落。
                        // 浏览共享词库没有课文句子来源，因此不构造 lessonSource。
                        DictionaryWordDetailView(wordID: word.id, service: service)
                    } label: {
                        DictionaryResultRow(word: word)
                    }
                    .accessibilityIdentifier("dictionary.browseWord.\(word.id)")
                }
                if model.isLoading {
                    AppStateView.loading(
                        message: "正在读取词条…",
                        inCard: false,
                        compact: !model.words.isEmpty
                    )
                } else if let message = model.errorMessage {
                    AppStateView.error(
                        title: "词条加载失败",
                        message: message,
                        actionTitle: "重试加载",
                        isRetrying: model.isLoading,
                        inCard: false,
                        compact: !model.words.isEmpty
                    ) {
                        actionTask = Task { await model.retry() }
                    }
                    .accessibilityIdentifier("dictionary.browseError")
                } else if model.hasLoaded {
                    if model.nextAfterId != nil {
                        // 显式按钮也适用于返回空页但仍带游标的情况，不依赖最后一行的 onAppear。
                        Button("加载更多（每页 50 词）") { actionTask = Task { await model.loadMore() } }
                            .buttonStyle(.appSecondary)
                            .accessibilityIdentifier("dictionary.browseMore")
                    } else if model.words.isEmpty {
                        AppStateView.empty(
                            symbol: "character.book.closed",
                            title: "暂无词条",
                            message: "当前分类下还没有可浏览的词条。",
                            inCard: false
                        )
                        .accessibilityIdentifier("dictionary.browseEnd")
                    } else {
                        Text("已加载全部词条")
                            .foregroundStyle(palette.textSecondary.color)
                            .accessibilityIdentifier("dictionary.browseEnd")
                    }
                }
            }
            .listRowBackground(palette.card.color)
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle(model.tag ?? "全部词条")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadIfNeeded() }
        .refreshable { await model.refresh() }
        .onDisappear {
            // 进入详情时保留已加载的列表和游标，返回后继续浏览；只取消未完成的网络任务。
            actionTask?.cancel()
            actionTask = nil
            model.cancel()
        }
    }
}

import SwiftUI

/// 标签目录沿用 Speaker 令牌与现有 insetGrouped 列表，不对应任何特定 Figma 页面。
@MainActor
struct DictionaryTagsView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let service: DictionaryService
    @StateObject private var model: DictionaryTagsModel
    @State private var retryTask: Task<Void, Never>?

    init(service: DictionaryService) {
        self.service = service
        _model = StateObject(wrappedValue: DictionaryTagsModel(fetch: service.tags))
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    DictionaryBrowseView(tag: nil, service: service)
                } label: {
                    Label("浏览全部词条", systemImage: "books.vertical")
                }
                .accessibilityIdentifier("dictionary.browseAll")
            } footer: {
                // 一个词可以有多个标签，所以不能把各标签词数相加当作全部词条数。
                Text(model.explanation)
            }
            .listRowBackground(palette.card.color)

            Section("标签") {
                ForEach(model.tags) { item in
                    NavigationLink {
                        DictionaryBrowseView(tag: item.tag, service: service)
                    } label: {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            // 标签按原文展示，也按原文传入下一页；不把 cet4、词频等映射成职场分类。
                            Text(item.tag).font(.headline)
                            Text("\(item.wordCount) 词")
                                .font(.subheadline)
                                .foregroundStyle(palette.textSecondary.color)
                        }
                        .padding(.vertical, Tokens.Spacing.xs)
                    }
                    .accessibilityIdentifier("dictionary.tag.\(item.tag)")
                }
                if model.isLoading {
                    AppStateView.loading(
                        message: "正在读取标签…",
                        inCard: false,
                        compact: !model.tags.isEmpty
                    )
                } else if let message = model.errorMessage {
                    AppStateView.error(
                        title: "标签加载失败",
                        message: message,
                        actionTitle: "重试加载",
                        isRetrying: model.isLoading,
                        inCard: false,
                        compact: !model.tags.isEmpty
                    ) {
                        retryTask = Task { await model.refresh() }
                    }
                    .accessibilityIdentifier("dictionary.tagsError")
                } else if model.hasLoaded && model.tags.isEmpty {
                    AppStateView.empty(
                        symbol: "tag",
                        title: "暂无标签",
                        message: "共享词库中暂无标签，可选择浏览全部词条。",
                        inCard: false
                    )
                    .accessibilityIdentifier("dictionary.tagsEmpty")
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
        .navigationTitle("按标签浏览")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.loadIfNeeded() }
        .refreshable { await model.refresh() }
        .onDisappear {
            // SwiftUI 会取消 .task；按钮创建的任务也要主动取消，代次检查负责拦截迟到响应。
            retryTask?.cancel()
            retryTask = nil
            model.cancel()
        }
    }
}

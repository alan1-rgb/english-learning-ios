import SwiftUI

/// 首页推入的完整词典页，复用首页 NavigationStack，系统自动显示返回按钮并支持侧滑返回。
/// 不嵌套导航栈，否则词典会成为新栈的根页面，无法沿原路径返回首页。
@MainActor
struct DictionaryView: View {
    let service: DictionaryService

    var body: some View {
        // 只有完整词典展示标签浏览；课文 sheet 直接使用下方 LookupView，流程保持不变。
        DictionaryLookupView(service: service, showsTagBrowsing: true, title: "查词")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// 可复用查词入口：外部只需传入选中的文本，不需要复制防抖、词形还原或网络逻辑。
/// 课文通过 initialQuery 传入单词，并固定 lessonSource，让详情收藏保留点词时的句子来源。
@MainActor
struct DictionaryLookupView: View {
    let service: DictionaryService
    let lessonSource: DictionaryLessonSource?
    let showsTagBrowsing: Bool
    // 按入口使用相应标题，保留课文弹层和词汇工具原有名称。
    let title: String
    @State private var query: String
    @State private var retry = 0
    @StateObject private var model: DictionarySearchModel

    init(service: DictionaryService, initialQuery: String = "", lessonSource: DictionaryLessonSource? = nil,
         showsTagBrowsing: Bool = false, title: String = "词典") {
        self.title = title
        self.service = service
        self.lessonSource = lessonSource
        self.showsTagBrowsing = showsTagBrowsing
        _query = State(initialValue: initialQuery)
        _model = StateObject(wrappedValue: DictionarySearchModel(fetch: service.search))
    }

    var body: some View {
        List {
            if showsTagBrowsing {
                Section {
                    NavigationLink {
                        DictionaryTagsView(service: service)
                    } label: {
                        Label("按标签浏览词库", systemImage: "tag")
                            .foregroundStyle(Tokens.Colors.textPrimary)
                    }
                    .accessibilityIdentifier("dictionary.browseTags")
                }
                .listRowBackground(Tokens.Colors.card)
            }
            switch model.phase {
            case .idle:
                Text("输入英文单词，查看释义和发音。")
                    .foregroundStyle(Tokens.Colors.textSecondary)
            case .waiting, .loading:
                ProgressView("正在查词…")
            case .empty:
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    Text("没有找到符合条件的词条")
                    Text("请检查拼写，或稍后重试。")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                    Button("重新查询") { retry += 1 }
                        .buttonStyle(.appSecondary)
                }
                .accessibilityIdentifier("dictionary.empty")
            case .failed:
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    Text("查词失败，请检查网络后重试。")
                    Button("重试") { retry += 1 }
                        .buttonStyle(.appSecondary)
                }
                .accessibilityIdentifier("dictionary.error")
            case .results:
                ForEach(model.results) { word in
                    NavigationLink {
                        DictionaryWordDetailView(wordID: word.id, service: service, lessonSource: lessonSource)
                    } label: {
                        DictionaryResultRow(word: word)
                    }
                    .listRowBackground(Tokens.Colors.card)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .tint(Tokens.Colors.primary)
        .navigationTitle(title)
        .safeAreaInset(edge: .top, spacing: 0) {
            // 系统 searchable 无法套用 Speaker 的框外标签和边框；替换为同一 query 的输入控件。
            // 搜索仍由下方 SearchIdentity 任务响应文字变化，原有防抖、取消与重试逻辑无需复制。
            TextField("输入英文单词", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .speakerInputStyle(label: "查词")
                .accessibilityIdentifier("dictionary.query")
                .padding(Tokens.Spacing.md)
                .background(Tokens.Colors.background)
        }
        // 输入与显式重试都是任务身份的一部分，系统在身份改变时先取消旧任务。
        .task(id: SearchIdentity(query: query, retry: retry)) { await model.search(query) }
        .onDisappear { model.cancel() }
    }

    private struct SearchIdentity: Equatable {
        let query: String
        let retry: Int
    }
}

/// 搜索结果组件只展示服务端返回的词头；有道缓存命中仍然显示来源。
struct DictionaryResultRow: View {
    let word: DictionaryWord

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(word.word).font(.headline).foregroundStyle(Tokens.Colors.textPrimary)
            if let phonetic = DictionaryText.readable(word.phonetic) {
                Text(phonetic).font(.subheadline).foregroundStyle(Tokens.Colors.textSecondary)
            }
            Text(word.summary).font(.subheadline).lineLimit(2)
                .foregroundStyle(Tokens.Colors.textSecondary)
            if word.isYoudao {
                Text("来源：有道词典").font(.caption).foregroundStyle(Tokens.Colors.textTertiary)
            }
        }
        .padding(.vertical, Tokens.Spacing.xs)
    }
}

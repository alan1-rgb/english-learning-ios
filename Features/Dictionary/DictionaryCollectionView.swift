import SwiftUI

/// 收藏按钮直接嵌入词典详情，普通词典与课文 sheet 共用，不另建查词或选书页面。
@MainActor
struct DictionaryCollectionView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: DictionaryCollectionModel
    // 紧凑详情已在词头提供真实收藏状态，旧来源按钮可关闭，避免两处按钮各自保存一份状态。
    var showsSourceFavorite = true
    @State private var showsBooks = false

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            if showsSourceFavorite, model.source != nil {
                Button {
                    Task { await model.collect() }
                } label: {
                    Label(model.collected ? "已收藏到生词本" : "收藏到生词本",
                          systemImage: model.collected ? "star.fill" : "star")
                }
                .buttonStyle(.appSecondary)
                .disabled(model.isSaving || model.collected)
                .accessibilityIdentifier("dictionary.collect")
            }
            DisclosureGroup("加入词书", isExpanded: $showsBooks) {
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    if model.isLoadingBooks { ProgressView("正在读取词书…") }
                    if let message = model.booksError {
                        Text(message).foregroundStyle(palette.textSecondary.color)
                        Button("重试读取词书") { Task { await model.loadBooks() } }
                            .disabled(model.isLoadingBooks)
                    }
                    if model.hasLoadedBooks && model.books.isEmpty {
                        Text("暂无可编辑词书，请先在生词本中新建词书。")
                            .foregroundStyle(palette.textSecondary.color)
                    }
                    ForEach(model.books) { book in
                        Button {
                            Task { await model.add(to: book) }
                        } label: {
                            Label(book.name, systemImage: model.addedBookIDs.contains(book.id) ? "checkmark" : "plus")
                        }
                        .disabled(model.isSaving || model.addedBookIDs.contains(book.id))
                        .accessibilityIdentifier("dictionary.addToBook.\(book.id)")
                    }
                }
            }
            .accessibilityIdentifier("dictionary.books")
            .onChange(of: showsBooks) { expanded in
                // 只有用户展开才读取词书，不让初始查词多出不必要的网络请求。
                if expanded && !model.hasLoadedBooks { Task { await model.loadBooks() } }
            }
            if model.isSaving { ProgressView("正在保存…") }
            if let message = model.errorMessage {
                Text(message).foregroundStyle(palette.textSecondary.color)
                    .accessibilityIdentifier("dictionary.collectionError")
                // 保存失败不禁用原按钮；再次点收藏或对应词书即可按原来源重试。
                Text("请检查网络后再次点击上方按钮重试。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
            if let notice = model.notice {
                Text(notice).foregroundStyle(palette.textSecondary.color)
                    .accessibilityIdentifier("dictionary.collectionNotice")
            }
        }
    }
}

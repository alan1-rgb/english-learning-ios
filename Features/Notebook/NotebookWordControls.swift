import SwiftUI

/// 图标按钮统一保留至少 44 × 44 点的触摸范围。
/// 可见内容只有图标；VoiceOver 仍会读出动作与说明，自动化测试也可用稳定标识找到按钮。
struct NotebookIconButton: View {
    let symbol: String
    let label: String
    let hint: String
    let identifier: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                .contentShape(Rectangle())
        }
        // List 中显式使用无样式按钮，避免同一行的多个 Button 被系统合并为整行点击动作。
        .buttonStyle(.plain)
        // 无样式按钮需要明确区分禁用颜色；状态由外层 .disabled 通过环境传入。
        .foregroundStyle(isEnabled ? Tokens.Colors.primary : Tokens.Colors.textTertiary)
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
    }
}

/// 列表与详情共用传入的播放器。重复点击会重新朗读，播放器会先取消上一轮请求或音频。
@MainActor
struct NotebookPronunciationButton: View {
    let word: NotebookWord
    @ObservedObject var pronunciation: DictionaryPronunciationModel
    @ObservedObject var preferences: TTSReadingPreferences
    let identifierPrefix: String

    var body: some View {
        NotebookIconButton(
            symbol: "speaker.wave.2.fill",
            label: "朗读 \(word.word)",
            hint: "按照当前发音偏好朗读这个单词",
            identifier: "\(identifierPrefix).pronunciation.\(word.id)"
        ) {
            pronunciation.play(word: word.dictionaryWord, accent: preferences.pronunciationAccent)
        }
        // 偏好对象本身是 ObservableObject。直接观察它才能收到口音修改，
        // 仅观察持有它的登录会话，不一定会转发这个嵌套对象的变化。
        .onChange(of: preferences.pronunciationAccent) { _ in pronunciation.stop() }
    }
}

/// 所有收藏、掌握操作都交给同一模型处理；视图不提前猜测成功，也不单独保存收藏副本。
@MainActor
struct NotebookWordActions: View {
    let word: NotebookWord
    @ObservedObject var model: NotebookModel
    let identifierPrefix: String

    var body: some View {
        HStack(spacing: 0) {
            NotebookIconButton(
                symbol: word.favorite ? "bookmark.fill" : "bookmark",
                label: "\(word.favorite ? "取消收藏" : "添加收藏") \(word.word)",
                hint: word.favorite ? "取消这个单词的收藏" : "收藏这个单词，方便以后复习",
                identifier: "\(identifierPrefix).favorite.\(word.id)"
            ) {
                Task { await model.perform(word.favorite ? .unfavorite : .favorite, word: word) }
            }
            .disabled(!model.canMutate)
            .accessibilityValue(word.favorite ? "已收藏" : "未收藏")

            // 掌握状态用实心图标表示，禁用后也能区分“已经掌握”和“暂时无法操作”。
            NotebookIconButton(
                symbol: word.status == .mastered ? "checkmark.circle.fill" : "checkmark",
                label: word.status == .mastered ? "\(word.word) 已掌握" : "标记掌握 \(word.word)",
                hint: word.status == .mastered ? "这个单词已经掌握" : "将这个单词移至已掌握",
                identifier: "\(identifierPrefix).master.\(word.id)"
            ) {
                Task { await model.perform(.master, word: word) }
            }
            // 已掌握的词保留图标，但不能重复提交；其他写入进行中时也由模型统一禁止操作。
            .disabled(!model.canMutate || word.status == .mastered)
            .accessibilityValue(word.status == .mastered ? "已掌握" : "未掌握")
        }
    }
}

/// 弹层遮住列表时也必须显示写入结果和刷新入口，用户才能理解按钮为何暂时不可用。
@MainActor
struct NotebookMutationFeedback: View {
    @ObservedObject var model: NotebookModel

    var body: some View {
        Group {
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
        }
    }
}

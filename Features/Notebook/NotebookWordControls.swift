import SwiftUI

/// 图标按钮统一保留至少 44 × 44 点的触摸范围。
/// 可见内容只有图标；VoiceOver 仍会读出动作与说明，自动化测试也可用稳定标识找到按钮。
/// 支持自定义启用态和禁用态颜色，让“未掌握次色、已掌握绿色、发音主蓝色”都能清晰表达。
struct NotebookIconButton: View {
    let symbol: String
    let label: String
    let hint: String
    let identifier: String
    /// 按钮可点击时的图标颜色，默认使用 Speaker 主蓝色。
    var tint: Color = Tokens.Colors.primary
    /// 按钮不可点击时的图标颜色，默认使用 Speaker 第三级文字色。
    var disabledTint: Color = Tokens.Colors.textTertiary
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                .contentShape(Rectangle())
        }
        // 在滚动列表和 List 中都显式使用无样式按钮，避免同一行的多个按钮相互抢占点击。
        .buttonStyle(.plain)
        // 无样式按钮不会自动变灰，这里按启用状态切换颜色；状态由外层 .disabled 传入。
        .foregroundStyle(isEnabled ? tint : disabledTint)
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

/// 单个收藏书签按钮：详情页导航栏右上角与组合操作区共用同一份写入逻辑；
/// 当存在根层 `AppUndoToast` 时，取消收藏走 5 秒延迟移出撤销链路，防止误点移除生词。
@MainActor
struct NotebookFavoriteButton: View {
    let word: NotebookWord
    @ObservedObject var model: NotebookModel
    let identifierPrefix: String
    @Environment(\.appUndoToast) private var undoToast

    var body: some View {
        NotebookIconButton(
            symbol: word.favorite ? "bookmark.fill" : "bookmark",
            label: "\(word.favorite ? "取消收藏" : "添加收藏") \(word.word)",
            hint: word.favorite ? "取消这个单词的收藏" : "收藏这个单词，方便以后复习",
            identifier: "\(identifierPrefix).favorite.\(word.id)"
        ) {
            if word.favorite, let undoToast, let staged = model.stageRemoval(wordID: word.id) {
                undoToast.showUndo("已移出生词本「\(staged.word)」") {
                    model.undoStagedRemoval(wordID: staged.id)
                } onCommit: {
                    Task { @MainActor in
                        let ok = await model.commitStagedRemoval(action: .unfavorite, word: staged)
                        if !ok {
                            undoToast.showError(model.mutationError ?? "移出生词本失败，已恢复列表。")
                        }
                    }
                }
            } else {
                AppHaptics.light()
                Task { await model.perform(word.favorite ? .unfavorite : .favorite, word: word) }
            }
        }
        .disabled(!model.canMutate)
        .accessibilityValue(word.favorite ? "已收藏" : "未收藏")
    }
}

/// 单个掌握勾号按钮：未掌握显示次文字色勾号，已掌握显示 Speaker 成功绿实心勾并禁止重复提交。
@MainActor
struct NotebookMasterButton: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let word: NotebookWord
    @ObservedObject var model: NotebookModel
    let identifierPrefix: String

    var body: some View {
        let isMastered = word.status == .mastered
        // 已掌握后虽然禁用按钮防止重复发请求，但仍保留成功绿，让用户一眼分辨状态。
        NotebookIconButton(
            symbol: isMastered ? "checkmark.circle.fill" : "checkmark",
            label: isMastered ? "\(word.word) 已掌握" : "标记掌握 \(word.word)",
            hint: isMastered ? "这个单词已经掌握" : "将这个单词移至已掌握",
            identifier: "\(identifierPrefix).master.\(word.id)",
            tint: isMastered ? palette.success.color : palette.textSecondary.color,
            disabledTint: isMastered ? palette.success.color : palette.textSecondary.color
        ) {
            AppHaptics.light()
            Task { await model.perform(.master, word: word) }
        }
        // 后端掌握协议是单向的，已掌握的词不再提交；其他写入进行中时由模型统一加锁。
        .disabled(!model.canMutate || isMastered)
        .accessibilityValue(isMastered ? "已掌握" : "未掌握")
    }
}

/// 所有收藏、掌握操作都交给同一模型处理；保留组合容器供需要同时展示两个按钮的场景复用。
@MainActor
struct NotebookWordActions: View {
    let word: NotebookWord
    @ObservedObject var model: NotebookModel
    let identifierPrefix: String

    var body: some View {
        HStack(spacing: 0) {
            NotebookFavoriteButton(word: word, model: model, identifierPrefix: identifierPrefix)
            NotebookMasterButton(word: word, model: model, identifierPrefix: identifierPrefix)
        }
    }
}

/// 弹层或详情内也需要展示写入结果和刷新入口，让用户知道按钮为何暂时不可用。
@MainActor
struct NotebookMutationFeedback: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: NotebookModel

    var body: some View {
        Group {
            if let notice = model.notice {
                Text(notice).font(.footnote).foregroundStyle(palette.accentText.color)
            }
            if let message = model.mutationError {
                Text(message).font(.footnote).foregroundStyle(palette.error.color)
            }
            if model.requiresRefresh && !model.isLoading {
                Button("刷新最新状态") { Task { await model.refresh() } }
                    .disabled(model.isMutating)
            }
        }
    }
}

/// 生词本页面的纯展示计算辅助：与 SwiftUI 视图解耦，方便在单元测试里直接验证边界条件。
enum NotebookPresentation {
    /// 计算列表分节左侧的标题：
    /// - 首次加载完成前显示当前分类名（例如“生词”）；
    /// - 服务端还有下一页游标时，只报“已加载 N 词”，不把未去重的后端计数相加虚报总数；
    /// - 全部加载完毕且无游标时，显示“共 N 词”。
    static func sectionTitle(
        filter: NotebookFilter,
        loadedCount: Int,
        hasLoaded: Bool,
        hasMore: Bool
    ) -> String {
        guard hasLoaded else { return filter.title }
        return hasMore ? "已加载 \(loadedCount) 词" : "共 \(loadedCount) 词"
    }

    /// 决定分节右侧是否显示“闪卡学习 >”入口：
    /// 只有支持练习的分类（生词/错词），且当前已有词条或仍有下一页可拉取时才显示。
    static func showsPracticeEntry(
        filter: NotebookFilter,
        loadedCount: Int,
        hasMore: Bool
    ) -> Bool {
        filter.supportsPractice && (loadedCount > 0 || hasMore)
    }

    /// 格式化列表和详情里展示的音标：清理空白与转义后，缺失返回 nil；
    /// 若原文未自带斜杠或中括号，补齐为 `/phonetic/`，与原型和查词页保持一致。
    static func formattedPhonetic(_ raw: String?) -> String? {
        guard let text = StudyText.readable(raw) else { return nil }
        if text.hasPrefix("/") || text.hasPrefix("[") {
            return text
        }
        return "/\(text)/"
    }

    /// 不同页签为空时的引导文案，默认生词页签直接沿用原型引导说明。
    static func emptySubtitle(for filter: NotebookFilter) -> String {
        switch filter {
        case .favorite:
            return "查词时点收藏，或在闪卡中标记重来。"
        case .mistaken:
            return "在闪卡中标记重来或困难的单词会收集在这里。"
        case .mastered:
            return "点击单词右侧的勾号，可将已熟悉单词移入已掌握。"
        }
    }
}

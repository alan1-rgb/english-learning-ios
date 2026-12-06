import SwiftUI

/// 沿用 Study 的导航栈；StateObject 只属于本页面，离页就清局，不把题目挂到全局学习模型上。
@MainActor
struct MatchingView: View {
    @StateObject private var model: MatchingModel
    @State private var roundTask: Task<Void, Never>?
    @State private var requestID = UUID()

    init(service: MatchingService) {
        _model = StateObject(wrappedValue: MatchingModel(service: service))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                Text("分别点击一个单词和一个释义，找出所有配对。可以先选任意一侧，再点已选卡可取消。")
                configuration
                if let error = model.booksError {
                    Text(error)
                    Button("重试词书列表") { Task { await model.loadBooks() } }
                        .disabled(model.isLoadingBooks || !model.canConfigure)
                }
                if let notice = model.notice {
                    Text(notice)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .accessibilityIdentifier("matching.notice")
                }
                if let error = model.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .accessibilityIdentifier("matching.error")
                }
                if model.isLoading { ProgressView("正在重新抽词…") }
                if let game = model.game {
                    roundContent(game)
                }
                Button(action: startRound) {
                    Text(startTitle)
                        .frame(maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canStart)
                .accessibilityIdentifier("matching.start")
                if let game = model.game, !game.isComplete {
                    Button("结束本局，更换来源或数量") { model.endRound() }
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                Text("这是纯本地练习，不影响正式学习排期，不向服务器提交用时或错误数。重新抽词或离开页面后，本局成绩清除。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
            .padding(Tokens.Spacing.lg)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("配对练习")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.source) {
            if model.source == .book { await model.loadBooks() }
        }
        .task(id: model.game?.mismatch?.id) {
            guard let id = model.game?.mismatch?.id else { return }
            // 按任务要求短暂提示 800ms，但不阻止继续点击；新错误会取消旧任务并换一个提示 ID。
            do { try await Task.sleep(nanoseconds: 800_000_000) }
            catch { return }
            model.clearMismatch(id: id)
        }
        .onDisappear {
            requestID = UUID()
            roundTask?.cancel()
            roundTask = nil
            model.leave()
        }
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Picker("词汇来源", selection: Binding(get: { model.source }, set: model.changeSource)) {
                ForEach(MatchingSource.allCases) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("matching.source")
            Text("每局词数")
            Picker("每局词数", selection: Binding(get: { model.count }, set: model.changeCount)) {
                ForEach(Array(MatchingService.counts), id: \.self) { count in
                    Text("\(count)").tag(count)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("matching.count")
            if model.source == .book {
                if model.isLoadingBooks {
                    ProgressView("正在读取词书…")
                } else if model.hasLoadedBooks && model.books.isEmpty {
                    Text("暂无可选词书，请先在生词本中添加词书，或更换来源。")
                }
                Picker("词书", selection: Binding(get: { model.bookID }, set: model.changeBook)) {
                    Text("请选择词书").tag(nil as String?)
                    ForEach(model.books) { book in
                        Text("\(book.name)（\(book.wordCount) 词）").tag(Optional(book.id))
                    }
                }
                .pickerStyle(.menu)
                .disabled(model.isLoadingBooks)
                .accessibilityIdentifier("matching.book")
            }
        }
        .disabled(!model.canConfigure)
    }

    @ViewBuilder
    private func roundContent(_ game: MatchingGame) -> some View {
        Text("已配对 \(game.matchedIDs.count) / \(game.words.count) · 错误 \(game.mistakes) 次")
            .monospacedDigit()
            .accessibilityIdentifier("matching.progress")
        if game.isComplete {
            Label("全部配对完成", systemImage: "checkmark.circle.fill")
                .fontWeight(.semibold)
            Text("用时 \(model.timeText) · 错误 \(game.mistakes) 次")
                .monospacedDigit()
                .accessibilityIdentifier("matching.result")
        } else {
            // TimelineView 只刷新时间文字，不用累计 tick 计时；切到后台再回来仍按实际经过时间计算。
            // 完成后此视图被移除，结算时间不再变化，也没有遗留的循环 Timer。
            TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                Text("用时 \(model.timeText)").monospacedDigit()
            }
            .accessibilityIdentifier("matching.time")
        }
        if game.mismatch != nil {
            Label("这两个不匹配，请再试一次。累计错配 \(game.mistakes) 次。", systemImage: "xmark.circle")
                .foregroundStyle(.red)
                .accessibilityIdentifier("matching.mismatch")
        }
        // 两列各自保持本局洗牌顺序，已匹配卡保留位置并标记，避免其他卡突然移动导致误触。
        // 不限制文字行数；较长释义和辅助功能大字体可以增高卡片并滚动查看。
        HStack(alignment: .top, spacing: Tokens.Spacing.sm) {
            VStack(spacing: Tokens.Spacing.sm) {
                Text("单词").fontWeight(.semibold)
                ForEach(game.words) { item in card(item, isWord: true, game: game) }
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: Tokens.Spacing.sm) {
                Text("释义").fontWeight(.semibold)
                ForEach(game.meanings) { item in card(item, isWord: false, game: game) }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func card(_ item: MatchingItem, isWord: Bool, game: MatchingGame) -> some View {
        let matched = game.matchedIDs.contains(item.id)
        let selected = (isWord ? game.selectedWordID : game.selectedMeaningID) == item.id
        let mistaken = (isWord ? game.mismatch?.wordID : game.mismatch?.meaningID) == item.id
        let border = mistaken ? Color.red : (selected ? Tokens.Colors.primary : Tokens.Colors.textTertiary)
        return Button {
            if isWord { model.selectWord(item.id) }
            else { model.selectMeaning(item.id) }
        } label: {
            VStack(spacing: Tokens.Spacing.xxs) {
                Text(verbatim: isWord ? item.word : item.meaning)
                    .fixedSize(horizontal: false, vertical: true)
                if matched { Label("已配对", systemImage: "checkmark") }
                else if selected { Text("已选择") }
                else if mistaken { Text("不匹配") }
            }
            .padding(Tokens.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.button))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.button).stroke(border, lineWidth: selected || mistaken ? 2 : 1))
        }
        .buttonStyle(.plain)
        .disabled(matched || game.isComplete)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("matching.\(isWord ? "word" : "meaning").\(item.id)")
    }

    private var startTitle: String {
        if model.isLoading { return "正在抽词…" }
        if let game = model.game { return game.isComplete ? "再来一局（重新抽词）" : "结束本局并重新抽词" }
        return model.errorMessage == nil ? "开始配对" : "重新取题"
    }

    private func startRound() {
        guard roundTask == nil, model.canStart else { return }
        requestID = UUID()
        let id = requestID
        roundTask = Task {
            await model.startRound()
            // 快速离页再进入时，旧任务的收尾不能清掉新请求的取消句柄。
            if id == requestID { roundTask = nil }
        }
    }
}

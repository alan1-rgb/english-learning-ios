import SwiftUI

/// 词汇配对页面：未开局时以单张配置卡选择词源/词数/词书；开局后收起配置区，
/// 首屏直接呈现原型同款的“配对进度 + 重新开始”顶栏、等高 2 列配对网格与底部状态反馈。
/// 沿用外层 NavigationStack，离页清局；所有配对判分与计时仍由 MatchingModel / MatchingGame 负责。
@MainActor
struct MatchingView: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize
    @StateObject private var model: MatchingModel
    @State private var roundTask: Task<Void, Never>?
    @State private var requestID = UUID()
    #if DEBUG
    /// 仅调试截图模式使用：设为 true 时进入页面自动抽词开局，直接展示 2 列配对网格。
    private let debugAutoStart: Bool

    init(service: MatchingService, debugAutoStart: Bool = false) {
        self.debugAutoStart = debugAutoStart
        _model = StateObject(wrappedValue: MatchingModel(service: service))
    }
    #else
    init(service: MatchingService) {
        _model = StateObject(wrappedValue: MatchingModel(service: service))
    }
    #endif

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: model.game == nil ? Tokens.Spacing.md : Tokens.Spacing.xxs) {
                    if let game = model.game {
                        if game.isComplete {
                            statusNotices
                            bottomFeedback(game)
                        } else {
                            roundContent(game)
                        }
                    } else {
                        setupContent
                    }
                }
                // 开局态的 44pt 顶栏按钮已自带视觉留白，不再额外加 2pt 顶距，把空间留给首屏卡片。
                // 底部仍保留 24pt（Tokens.Spacing.xl），确保滚到底部不紧贴 Tab 栏。
                .id("matching.top")
                .padding(.horizontal, Tokens.Spacing.md)
                .padding(.top, model.game == nil ? Tokens.Spacing.xs : 0)
                .padding(.bottom, Tokens.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // 新局及换源时回到顶部；普通选词不会改变开局时间，也就不会抢走用户的滚动位置。
            .onChange(of: model.game?.startedAt) { _ in scroll.scrollTo("matching.top", anchor: .top) }
            // 结束时用结算页替换不可点击的棋盘，短屏也不必穿过已配对的十多张卡片。
            .onChange(of: model.game?.isComplete) { done in
                if done == true { scroll.scrollTo("matching.top", anchor: .top) }
            }
        }
        // 显式展示滚动指示条，提示 10 词以上对局下方还有待滚动配对行。
        .scrollIndicators(.visible)
        .appPageCanvas(grouped: true)
        .foregroundStyle(palette.textPrimary.color)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        // 对齐原型及 HubRoute.matching 的标题“词汇配对”。
        .navigationTitle("词汇配对")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.source) {
            if model.source == .book { await model.loadBooks() }
        }
        #if DEBUG
        .task {
            // 调试截图路由请求自动开局时，首次加载即抽词进入 2 列配对网格，不改动正常点击开局流程。
            if debugAutoStart && model.game == nil {
                startRound()
            }
        }
        #endif
        .task(id: model.game?.mismatch?.id) {
            guard let id = model.game?.mismatch?.id else { return }
            // 按既有约定短暂提示 800ms，不阻止用户继续点击；新的错配会自动取消旧倒计时。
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

    // MARK: - 未开局配置态

    /// 未开局时展示玩法说明、单张配置卡与满宽主按钮；完整保留来源、词数与词书筛选能力。
    private var setupContent: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            Text("分别点击一个英文单词和一个中文释义，找出全部配对。再点已选卡片可取消。")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(palette.textSecondary.color)

            configurationCard

            statusNotices

            if model.isLoading {
                ProgressView("正在重新抽词…")
                    .progressViewStyle(AppProgressViewStyle())
            }

            Button(action: startRound) {
                Text(setupStartTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .disabled(!model.canStart)
            .accessibilityIdentifier("matching.start")

            Text("这是纯本地练习，不影响正式学习排期，不向服务器提交用时或错误数。重新抽词或离开页面后，本局成绩清除。")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)
        }
    }

    /// 配置卡片：把词汇来源、每局词数和词书选择收拢在单张 Speaker 灰卡内。
    private var configurationCard: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            HStack {
                Text("词汇来源")
                    .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .medium)
                Spacer()
                Picker("词汇来源", selection: Binding(get: { model.source }, set: model.changeSource)) {
                    ForEach(MatchingSource.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
                .pickerStyle(.menu)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .accessibilityIdentifier("matching.source")
            }

            AppHairline()

            VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                Text("每局词数")
                    .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .medium)
                // 分段控件只在普通字号使用，辅助字号把选项交给系统菜单，避免五个数字挤在一行。
                Group {
                    if typeSize.isAccessibilitySize { countPicker.pickerStyle(.menu) }
                    else { countPicker.pickerStyle(.segmented) }
                }
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .accessibilityIdentifier("matching.count")
            }

            if model.source == .book {
                AppHairline()

                if model.isLoadingBooks {
                    ProgressView("正在读取词书…")
                        .progressViewStyle(AppProgressViewStyle())
                } else if model.hasLoadedBooks && model.books.isEmpty {
                    Text("暂无可选词书，请先在生词本中添加词书，或更换来源。")
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }

                if let error = model.booksError {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text(error)
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                            .foregroundStyle(palette.error.color)
                        Button("重试词书列表") { Task { await model.loadBooks() } }
                            .disabled(model.isLoadingBooks || !model.canConfigure)
                    }
                }

                VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                    Text("词书")
                        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .medium)
                    // 词书名另起一行，让选择器可以使用整张卡片的宽度。
                    Picker("词书", selection: Binding(get: { model.bookID }, set: model.changeBook)) {
                        Text("请选择词书").tag(nil as String?)
                        ForEach(model.books) { book in
                            Text("\(book.name)（\(book.wordCount) 词）").tag(Optional(book.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .disabled(model.isLoadingBooks)
                    .accessibilityIdentifier("matching.book")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!model.canConfigure)
        .speakerCard()
    }

    private var countPicker: some View {
        Picker("每局词数", selection: Binding(get: { model.count }, set: model.changeCount)) {
            ForEach(Array(MatchingService.counts), id: \.self) { count in
                Text("\(count)").tag(count)
            }
        }
    }

    /// 抽词提示与错误信息：词数不足 8 个或实际词数少于请求时给出高对比提示。
    @ViewBuilder
    private var statusNotices: some View {
        if let notice = model.notice {
            Text(notice)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
                .accessibilityIdentifier("matching.notice")
        }
        if let error = model.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                .foregroundStyle(palette.error.color)
                .accessibilityIdentifier("matching.error")
        }
    }

    // MARK: - 进行中与结算态

    /// 开局后的核心内容：顶栏进度与重开、紧凑用时/换源条、等高 2 列配对网格与底部状态区。
    @ViewBuilder
    private func roundContent(_ game: MatchingGame) -> some View {
        // 合并顶头两行到独立紧凑块：两个右侧按钮都保留完整的 44pt 无障碍触控高度，
        // 同时消除旧版两行之间叠加的 16pt 外层间距，为下方配对网格释放约 45pt 宝贵首屏高度。
        let headerLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: Tokens.Spacing.sm))
        VStack(alignment: .leading, spacing: 0) {
            // 对齐原型 .section 顶部进度行：左“配对进度  X / Y”粗体大字，右“重新开始 >”链接按钮。
            headerLayout {
                Text("配对进度  \(game.matchedIDs.count) / \(game.words.count)")
                    .designFont(Tokens.Typography.titleSmall.size, relativeTo: .title3, weight: .bold)
                    .monospacedDigit()
                    .accessibilityIdentifier("matching.progress")

                if !typeSize.isAccessibilitySize { Spacer(minLength: Tokens.Spacing.xs) }

                Button(action: startRound) {
                    HStack(spacing: Tokens.Spacing.xxs) {
                        Text("重新开始")
                        Image(systemName: "chevron.right")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption2, weight: .semibold)
                    }
                    .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline, weight: .medium)
                    .foregroundStyle(model.canStart ? palette.accentText.color : palette.textDisabled.color)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .buttonStyle(.plain)
                .disabled(!model.canStart)
                .accessibilityIdentifier("matching.restart")
            }

            // 紧凑元信息行：左侧实时显示用时与错配次数，右侧提供随时返回配置卡的“更换来源”入口。
            headerLayout {
                if game.isComplete {
                    Text("用时 \(model.timeText) · 错误 \(game.mistakes) 次")
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                        .monospacedDigit()
                        .accessibilityIdentifier("matching.result")
                } else {
                    // TimelineView 只负责刷新显示文本，不靠累计 tick 计时，后台切回仍按真实流逝时间计算。
                    TimelineView(.periodic(from: .now, by: 0.2)) { _ in
                        Text("用时 \(model.timeText) · 错误 \(game.mistakes) 次")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                            .foregroundStyle(palette.textSecondary.color)
                            .monospacedDigit()
                    }
                    .accessibilityIdentifier("matching.time")
                }

                if !typeSize.isAccessibilitySize { Spacer(minLength: Tokens.Spacing.xs) }

                Button("更换来源") { model.endRound() }
                    .designFont(Tokens.Typography.labelSmall.size, relativeTo: .footnote, weight: .medium)
                    .foregroundStyle(model.isLoading ? palette.textDisabled.color : palette.accentText.color)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .disabled(model.isLoading)
                    .accessibilityIdentifier("matching.changeSource")
            }
        }

        statusNotices

        if model.isLoading {
            ProgressView("正在重新抽词…")
                .progressViewStyle(AppProgressViewStyle())
        }

        // 等高 2 列配对网格：使用 iOS 16 原生 Grid + GridRow，保证同行左右两卡严格等高、
        // 并且在 Dynamic Type 大字号下依然保持 2 列不退化为单列，同时完整保留原有洗牌顺序。
        let rows = MatchingCardPresentation.rows(for: game)
        let firstScreenRowCount = 8
        let rowSpacingReduction: CGFloat = 1.5
        // 大字号本就需要纵向滚动，不插入专用于常规字号的折页空隙。
        let firstScrollableRowID = typeSize.isAccessibilitySize ? nil : rows.dropFirst(firstScreenRowCount).first?.id
        // 前八行之间有 7 道间距，每道收紧 1.5pt，第八行底边就能上移 10.5pt；
        // 卡片高度不变，遇到长释义或大字号时，整行依然可以自然撑高。
        Grid(horizontalSpacing: Tokens.Spacing.sm, verticalSpacing: Tokens.Spacing.xs - rowSpacingReduction) {
            ForEach(rows) { row in
                // 到第九行前一共收紧了 8 道间距，把这 12pt 加回第九行上方，
                // 保持它原来的起点，避免旧系统提供更多首屏空间时反而露出半张卡。
                let topPadding = row.id == firstScrollableRowID ? CGFloat(firstScreenRowCount) * rowSpacingReduction : 0
                GridRow {
                    card(row.word, isWord: true, game: game)
                        .padding(.top, topPadding)
                    card(row.meaning, isWord: false, game: game)
                        .padding(.top, topPadding)
                }
            }
        }
        .frame(maxWidth: .infinity)

        bottomFeedback(game)
            .padding(.top, Tokens.Spacing.xs)
    }

    /// 网格下方的居中提示或完成摘要卡。
    @ViewBuilder
    private func bottomFeedback(_ game: MatchingGame) -> some View {
        switch MatchingCardPresentation.statusHint(for: game) {
        case .playing(let message):
            Text(message)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                .foregroundStyle(palette.textSecondary.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, Tokens.Spacing.xs)

        case .mismatch(let message):
            Label(message, systemImage: "xmark.circle.fill")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote, weight: .medium)
                .foregroundStyle(palette.error.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, Tokens.Spacing.xs)
                .accessibilityIdentifier("matching.mismatch")

        case .complete(let message):
            VStack(spacing: Tokens.Spacing.sm) {
                Label(message, systemImage: "checkmark.circle.fill")
                    .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .semibold)
                    .foregroundStyle(palette.success.color)

                Text("用时 \(model.timeText) · 错误 \(game.mistakes) 次")
                    .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                    .foregroundStyle(palette.textSecondary.color)
                    .monospacedDigit()

                Button(action: startRound) {
                    Text(model.isLoading ? "正在抽词…" : "再来一局").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(!model.canStart)
                .accessibilityIdentifier("matching.start")

                Button {
                    model.endRound()
                } label: {
                    Text("更换来源或数量").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appSecondary)
                .disabled(model.isLoading)
                .accessibilityIdentifier("matching.changeSource")
            }
            .frame(maxWidth: .infinity)
            .speakerCard()
            .padding(.top, Tokens.Spacing.xs)
        }
    }

    /// 单张配对卡片：圆角 16pt、最小高度 62pt，内容居中并可随长释义或大字号自动撑高整行。
    /// 四态全部采用方案 B 语义颜色，彻底清除硬编码红蓝值。
    private func card(_ item: MatchingItem, isWord: Bool, game: MatchingGame) -> some View {
        let state = MatchingCardPresentation.state(itemID: item.id, isWord: isWord, game: game)
        let title = isWord ? item.word : item.meaning
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.card, style: .continuous)

        return Button {
            if isWord { model.selectWord(item.id) }
            else { model.selectMeaning(item.id) }
        } label: {
            Group {
                if state == .matched {
                    // 已配对卡在文案前展示绿勾，同时降透明度并保留占位，避免其他卡片跳位导致误触。
                    HStack(spacing: Tokens.Spacing.xxs) {
                        Image(systemName: "checkmark")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .bold)
                            .foregroundStyle(palette.success.color)
                        Text(verbatim: title)
                            .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .medium)
                            .foregroundStyle(palette.textPrimary.color)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(verbatim: title)
                        .designFont(
                            Tokens.Typography.bodyTextMedium.size,
                            relativeTo: .body,
                            weight: state == .selected ? .bold : .medium
                        )
                        .foregroundStyle(cardForeground(for: state))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // 卡片内边距收紧为水平 10pt、垂直 8pt，最小高度 62pt（仍远超 44pt 触控红线），
            // 可完整容纳 2 行中文释义，遇到更长文案或辅助大字号时仍由 fixedSize(vertical: true) 自动撑高整行。
            .padding(.horizontal, 10)
            .padding(.vertical, Tokens.Spacing.xs)
            // maxHeight: .infinity 配合 GridRow 让同行较矮的卡片自动拉伸到与较高卡片完全等高。
            .frame(maxWidth: .infinity, minHeight: 62, maxHeight: .infinity)
            .background(cardBackground(for: state), in: shape)
            .overlay {
                if let strokeColor = cardBorderColor(for: state) {
                    shape.strokeBorder(strokeColor, lineWidth: state == .mistaken ? 2 : 1)
                }
            }
            .opacity(state == .matched ? 0.45 : 1)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(state == .matched || game.isComplete)
        .accessibilityAddTraits(state == .selected ? .isSelected : [])
        .accessibilityValue(cardAccessibilityValue(for: state))
        .uiLayoutMeasured("matching.\(isWord ? "word" : "meaning").\(item.id)")
    }

    private func cardBackground(for state: MatchingCardVisualState) -> Color {
        switch state {
        case .selected: return palette.primaryFill.color
        case .mistaken: return palette.error.color.opacity(0.08)
        case .normal, .matched: return palette.card.color
        }
    }

    private func cardForeground(for state: MatchingCardVisualState) -> Color {
        switch state {
        case .selected: return palette.onPrimary.color
        case .mistaken: return palette.error.color
        case .normal, .matched: return palette.textPrimary.color
        }
    }

    private func cardBorderColor(for state: MatchingCardVisualState) -> Color? {
        switch state {
        case .selected: return nil
        case .mistaken: return palette.error.color
        case .normal, .matched: return palette.border.color
        }
    }

    private func cardAccessibilityValue(for state: MatchingCardVisualState) -> String {
        switch state {
        case .matched: return "已配对"
        case .selected: return "已选择"
        case .mistaken: return "不匹配"
        case .normal: return ""
        }
    }

    private var setupStartTitle: String {
        if model.isLoading { return "正在抽词…" }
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

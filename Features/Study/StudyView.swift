import SwiftUI

/// 学习页顶栏、单词工具弹层与闪卡「完整释义」共用的二级路由。
/// 使用显式路径枚举配合 `NavigationStack(path:)`，在 iOS 16 上稳定支持关闭底部弹层后再推入目标页面。
private enum StudyToolDestination: Hashable {
    case wordsCenter
    case dictionary
    case wordbook
    case notebook
    case matching
    case grammar
    case wordDetail(wordID: String)
}

/// 单词学习主页面（对齐原型 `study` 与 `spell` 两页）：
/// - 顶栏：左「单词」标题 + 右 2 个 44×44 图标按钮（生词本 / 单词工具）；
/// - 模式行：左圆角分段控件（闪卡 | 拼写）+ 右动态控件（闪卡为「沉浸 + Switch」，拼写为「单词中心」）；
/// - 进度行：已学 N + 6pt 胶囊细进度条 + 剩余 M + 范围按钮（今日/复习，弹出底部「学习范围」sheet）；
/// - 中央伸缩卡片区 + 底部卡外统一评分热区（闪卡揭晓后显示 4 档，拼写判定后显示 3 档或重来提交钮）。
@MainActor
struct StudyView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: StudyModel
    /// 可选传入的聚合页依赖：主 Tab 与外部入口传入后，可从本页直接进入 P2 单词中心。
    /// 默认 nil 以保持单测直接构造 `StudyView(model: model)` 的兼容性。
    var hubs: LearningHubDependencies? = nil
    /// 当本页本身是从「单词中心」弹层打开时，传入关闭动作直接返回，避免页面反复嵌套。
    var onOpenWordsCenter: (() -> Void)? = nil
    /// 外部根 Tab 重置递增信号（默认 0 保持单测 `StudyView(model:)` 零改动兼容）：
    /// 变化时在不重建 `NavigationStack` 的前提下，禁用动画清空工具路径并收起局部弹层。
    var resetSignal: Int = 0
    @State private var toolPath: [StudyToolDestination] = []
    @State private var showingTools = false
    @State private var showingScopeSheet = false
    @State private var showingPreviousCard = false
    @State private var showingHelp = false
    @State private var showingError = false
    @State private var isSpellingEditing = false
    @State private var dismissKeyboardSignal = 0
    @Namespace private var modeSelectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        NavigationStack(path: $toolPath) {
            VStack(spacing: Tokens.Spacing.xxs) {
                header
                // 拼写编辑聚焦时收起模式行腾出纵向空间；这只影响布局，不会重建模型或清空已输入的字母。
                if !isSpellingEditing { modePickers }
                progress
                status
                GeometryReader { geometry in
                    ZStack { cardContent(size: geometry.size) }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .uiLayoutProbe("study.cardArea")
                        // 动画挂在身份不变的容器上，新旧卡才会共同参加切词转场。
                        .appAnimation(Tokens.Motion.flashcard, value: model.currentCard?.id, reduceMotion: reduceMotion)
                }
                bottomActionArea
            }
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .padding(.horizontal, Tokens.Spacing.md)
            // 顶栏按钮与底栏评分热区各自已有足够呼吸边距，外层上下只需 2pt 保护边距，把更多高度让给小屏卡片。
            .padding(.vertical, 2)
            .background {
                // 只有卡片外的空白接收收键盘点击；TextField 自身的光标、选区与粘贴不受影响。
                palette.background.color
                    .contentShape(Rectangle())
                    .onTapGesture { dismissKeyboardSignal += 1 }
            }
            .appPageCanvas(grouped: true)
            .navigationTitle("单词")
            .navigationBarTitleDisplayMode(.inline)
            // 根页使用自绘紧凑标题行；推入的二级页面统一显式恢复系统导航返回栏。
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: StudyToolDestination.self) { destination in
                toolDestinationView(destination)
                    .toolbar(.visible, for: .navigationBar)
            }
            .task(id: model.scope) { await model.loadIfNeeded() }
            .onChange(of: model.currentCard?.id) { _ in isSpellingEditing = false }
            .onChange(of: model.mode) { _ in isSpellingEditing = false }
            .sheet(isPresented: $showingTools) { toolsSheet }
            .sheet(isPresented: $showingScopeSheet) { scopeSheet }
            .sheet(isPresented: $showingPreviousCard) {
                if let card = model.lastCompletedCard { StudyPreviousCardView(card: card) }
            }
            .alert("操作说明", isPresented: $showingHelp) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text("点卡片翻面，点音标听发音。左右滑动只浏览，不会记录成绩。翻面后点下方四个按钮之一评分；拼写答对后也可自选回忆难度。")
            }
            .alert("学习提示", isPresented: $showingError) {
                Button("知道了", role: .cancel) { }
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onChange(of: resetSignal) { _ in
                // 点击底栏「单词」Tab 或从首页点「开始今日学习」时，仅清空二级工具栈与关闭局部弹层，
                // 始终保留单一永久 NavigationStack 实例与当前 StudyModel 业务队列。
                if !toolPath.isEmpty {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        toolPath.removeAll()
                    }
                }
                if showingTools { showingTools = false }
                if showingScopeSheet { showingScopeSheet = false }
                if showingPreviousCard { showingPreviousCard = false }
            }
        }
    }

    /// 顶栏（对齐原型）：左「单词」18pt 半粗体标题 + 右仅 2 个 44×44 圆形热区按钮（生词本 + 单词工具）。
    private var header: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            Text("单词")
                .designFont(Tokens.Typography.titleSmall.size, relativeTo: .headline, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
            Spacer(minLength: Tokens.Spacing.xs)
            Button {
                openTool(.notebook)
            } label: {
                Image(systemName: "bookmark")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                    .contentShape(Circle())
            }
            .accessibilityLabel("生词本")
            .accessibilityIdentifier("study.notebook")

            Button {
                showingTools = true
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 19, weight: .medium))
                    .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                    .contentShape(Circle())
            }
            .accessibilityLabel("单词工具")
            .accessibilityIdentifier("study.tools")
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accentText.color)
        .studyMeasured("study.header")
        .simultaneousGesture(TapGesture().onEnded { dismissKeyboardSignal += 1 })
    }

    /// 模式切换行（对齐原型）：
    /// - 左侧：`闪卡 | 拼写` 圆角分段控件（轨道圆角 12pt 内边距 3pt，项圆角 10pt 最小高 35pt）；
    /// - 右侧：闪卡模式为「沉浸 + 48×29 Switch」，拼写模式切换为可点的「单词中心」链接按钮。
    private var modePickers: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            modeSegmentedControl
                .disabled(!model.canChangeMode)
                .accessibilityIdentifier("study.mode")

            if model.mode == .spelling {
                Button(action: openWordsCenter) {
                    Text("单词中心")
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline, weight: .semibold)
                        .foregroundStyle(palette.accentText.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, Tokens.Spacing.xs)
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("单词中心")
                .studyMeasured("study.wordsCenter")
            } else {
                immersiveSwitchControl
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .studyMeasured("study.modes")
    }

    /// 左侧圆角分段控件：选中项采用 Speaker 页面底色 + 主文字加粗 + 细边框，大字号自动微缩避免折行。
    /// 使用 `matchedGeometryEffect` 配合方案 B `snappy` 弹簧完成胶囊滑移，开启「减弱动态效果」时即时切换。
    private var modeSegmentedControl: some View {
        let trackShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let segmentFontSize: CGFloat = dynamicTypeSize >= .accessibility1 ? 13 : Tokens.Typography.labelSmall.size
        return HStack(spacing: 0) {
            ForEach(StudyModel.Mode.allCases, id: \.self) { mode in
                let selected = model.mode == mode
                let itemShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                Button {
                    if model.mode != mode {
                        AppHaptics.tap()
                    }
                    model.changeMode(mode)
                } label: {
                    Text(mode.rawValue)
                        .designFont(segmentFontSize, relativeTo: .subheadline, weight: selected ? .semibold : .medium)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 35)
                        .foregroundStyle(selected ? palette.textPrimary.color : palette.textSecondary.color)
                        .background {
                            if selected {
                                itemShape
                                    .fill(palette.background.color)
                                    .overlay { itemShape.strokeBorder(palette.border.color, lineWidth: 1) }
                                    .matchedGeometryEffect(id: "study.mode.selected", in: modeSelectionNamespace)
                            }
                        }
                        .contentShape(itemShape)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(palette.card.color, in: trackShape)
        .overlay {
            trackShape.strokeBorder(palette.border.color, lineWidth: 1)
        }
        .appAnimation(Tokens.Motion.snappy, value: model.mode, reduceMotion: reduceMotion)
    }

    /// 闪卡模式右侧的「沉浸 + Switch」控件：
    /// 尺寸严格按原型（轨道 48×29pt，白球 23×23pt），配色严格使用 Speaker 主色与边框色（不抄原型绿），
    /// 并通过 `.accessibilityRepresentation` 向 VoiceOver 暴露原生开关语义。
    private var immersiveSwitchControl: some View {
        let isOn = model.isImmersive
        return Button {
            AppHaptics.tap()
            model.setImmersive(!isOn)
        } label: {
            HStack(spacing: 6) {
                Text("沉浸")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .medium)
                    .foregroundStyle(palette.textPrimary.color)
                    .lineLimit(1)
                Capsule()
                    // 同步复用 AppToggleStyle 的高辨识度开关配色公式：
                    // 关闭态轨道改用 textPrimary@22% 并叠加轻描边，避免在浅色背景上几乎看不见；
                    // 圆形滑块叠加轻投影，确保白球边界锐利清晰。
                    .fill(AppToggleStyle.trackFill(isOn: isOn, isEnabled: true))
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill(palette.onPrimary.color)
                            .shadow(color: AppToggleStyle.thumbShadowColor, radius: 1.5, y: 1)
                            .frame(width: 23, height: 23)
                            .padding(3)
                    }
                    .overlay {
                        Capsule().strokeBorder(isOn ? Color.clear : AppToggleStyle.offTrackStroke, lineWidth: 1)
                    }
                    .frame(width: 48, height: 29)
                    .appAnimation(Tokens.Motion.standard, value: isOn, reduceMotion: reduceMotion)
            }
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle("沉浸", isOn: Binding(get: { model.isImmersive }, set: { model.setImmersive($0) }))
                .toggleStyle(.switch)
        }
        .studyMeasured("study.presentation")
    }

    /// 进度与学习范围行（对齐原型）：已学 N + 6pt 胶囊进度条 + 剩余 M + 范围按钮（今日/复习 ⌄）。
    private var progress: some View {
        let remaining = max(0, model.totalCount - model.completedCount)
        let fraction = model.totalCount > 0
            ? min(1, max(0, Double(model.completedCount) / Double(model.totalCount)))
            : 0
        return HStack(spacing: Tokens.Spacing.xs) {
            // 左边只读已确认评分数，右边读队列剩余数；滑动浏览切词不会改变这两个数字。
            Text("已学 \(model.completedCount)")
                .monospacedDigit()
                .appNumericTextTransition(reduceMotion: reduceMotion)
                .appAnimation(Tokens.Motion.snappy, value: model.completedCount, reduceMotion: reduceMotion)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(palette.textSecondary.color)
                .accessibilityLabel("已学 \(model.completedCount) 词")
                .studyMeasured("study.progress.learned")

            // 6pt 高胶囊细进度条（对齐原型 `.track`），使用 Speaker 浅蓝轨道 + 主蓝填充。
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.surfaceBlue.color)
                    Capsule()
                        .fill(palette.primaryFill.color)
                        .frame(width: max(0, proxy.size.width * fraction))
                        .appAnimation(Tokens.Motion.snappy, value: model.completedCount, reduceMotion: reduceMotion)
                }
            }
            .frame(minWidth: 30, maxWidth: .infinity, minHeight: 6, maxHeight: 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("学习进度")
            .accessibilityValue("\(Int((fraction * 100).rounded()))%")
            .studyMeasured("study.progress.bar")

            Text("剩余 \(remaining)")
                .monospacedDigit()
                .appNumericTextTransition(reduceMotion: reduceMotion)
                .appAnimation(Tokens.Motion.snappy, value: remaining, reduceMotion: reduceMotion)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(palette.textSecondary.color)
                .accessibilityLabel("剩余 \(remaining) 词")
                .studyMeasured("study.progress.remaining")

            Button {
                dismissKeyboardSignal += 1
                showingScopeSheet = true
            } label: {
                HStack(spacing: 3) {
                    Text(model.scope == .due ? "复习" : "今日")
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(palette.accentText.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("学习范围：\(model.scope.rawValue)")
            .accessibilityIdentifier("study.scope")
            .studyMeasured("study.progress.scope")
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
        .studyMeasured("study.progress")
        .simultaneousGesture(TapGesture().onEnded { dismissKeyboardSignal += 1 })
    }

    /// 卡片外下方的统一拇指评分/提交热区：
    /// - 闪卡模式：翻面前隐藏（留 14pt 间距），揭晓后显示 4 档评分按钮；
    /// - 拼写模式：判定前隐藏（非编辑态留 14pt 间距），判定后统一展示 3 档自评或重来/重试提交按钮。
    @ViewBuilder
    private var bottomActionArea: some View {
        if model.currentCard != nil {
            if model.mode == .flashcard {
                if model.showsAnswer {
                    StudyRatingButtons(
                        canRate: model.canRate,
                        intervalText: { model.preview?.intervalText(for: $0) ?? "读取中…" },
                        identifierPrefix: "study",
                        compact: true
                    ) { rating in
                        Task {
                            await model.rate(rating)
                            if model.errorMessage == nil {
                                if model.isOfflineMode {
                                    AppHaptics.warning()
                                } else {
                                    AppHaptics.success()
                                }
                            } else {
                                AppHaptics.error()
                            }
                        }
                    }
                    // 外层 VStack 本身已有 4pt spacing，这里加 8pt 顶部内距即可精确达到原型 12pt 的卡底到评分区间距。
                    .padding(.top, Tokens.Spacing.xs)
                    .padding(.bottom, 2)
                } else {
                    Spacer().frame(height: 14)
                }
            } else if let check = model.spellingCheck {
                spellingBottomAction(correct: check.correct)
                    .padding(.top, Tokens.Spacing.xs)
                    .padding(.bottom, 2)
            } else if !isSpellingEditing {
                Spacer().frame(height: 14)
            }
        }
    }

    /// 拼写判定后的卡外底部操作区：
    /// 1) 存在 pending 失败提交时，只能重发原幂等 UUID，展示「重试保存成绩」；
    /// 2) 首答正确时，展示 3 档评分按钮（困难/良好/简单，遵循后端首对不可选 Again），点即选中并提交；
    /// 3) 首答错误时，展示「重来 · <间隔> · 下一词」主按钮，按既有 Again 协议保存。
    @ViewBuilder
    private func spellingBottomAction(correct: Bool) -> some View {
        if model.hasPendingReview {
            Button {
                dismissKeyboardSignal += 1
                Task { await model.retryReview() }
            } label: {
                Text(model.isSubmitting ? "正在保存…" : "重试保存成绩")
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .disabled(model.isSubmitting)
            .studyMeasured("study.spelling.next")
        } else if correct {
            StudyRatingButtons(
                canRate: model.canSubmitSpelling,
                intervalText: { model.preview?.intervalText(for: $0) ?? "读取中…" },
                identifierPrefix: "study.spelling",
                compact: true,
                ratings: model.shownSpellingRatings
            ) { rating in
                dismissKeyboardSignal += 1
                model.selectSpellingRating(rating)
                Task { await model.submitSpelling() }
            }
        } else {
            Button {
                dismissKeyboardSignal += 1
                Task { await model.submitSpelling() }
            } label: {
                Text(model.isSubmitting ? "正在保存…" : "重来 · \(model.spellingIntervalText) · 下一词")
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.appPrimary)
            .disabled(!model.canSubmitSpelling)
            .accessibilityHint("首次答错按重来保存，纠错不改变成绩")
            .studyMeasured("study.spelling.next")
        }
    }

    /// 底部「学习范围」弹层（对齐原型 `sheet('学习范围')`）：
    /// 包含今日学习、到期复习、单词中心，并保留 iOS 既有的「刷新卡片与间隔」与「回看上一词」业务操作。
    private var scopeSheet: some View {
        NavigationStack {
            List {
                Section("学习范围") {
                    ForEach(StudyModel.Scope.allCases, id: \.self) { scope in
                        Button {
                            showingScopeSheet = false
                            Task { await model.load(scope: scope) }
                        } label: {
                            HStack(spacing: Tokens.Spacing.sm) {
                                sheetIconTile(symbol: scope == .all ? "rectangle.stack" : "clock")
                                Text(scope.rawValue)
                                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                                    .foregroundStyle(palette.textPrimary.color)
                                Spacer(minLength: 0)
                                if model.scope == scope {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(palette.accentText.color)
                                }
                            }
                            .frame(minHeight: 53)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!model.canReload)
                        .accessibilityIdentifier("study.scope.\(scope == .all ? "today" : "due")")
                    }
                }
                .listRowBackground(palette.card.color)

                Section("快捷操作") {
                    if hasWordsCenterEntry {
                        toolRow(title: "单词中心", subtitle: "查看今日学习、复习与全部词汇工具",
                                symbol: "square.grid.2x2", identifier: "study.scope.wordsCenter") {
                            showingScopeSheet = false
                            openWordsCenter()
                        }
                    }
                    toolRow(title: "刷新卡片与间隔", subtitle: "重新同步当前范围的队列与 FSRS 预览",
                            symbol: "arrow.clockwise", identifier: "study.scope.refresh") {
                        showingScopeSheet = false
                        Task { await model.load(scope: model.scope) }
                    }
                    .disabled(!model.canReload)

                    if model.lastCompletedCard != nil {
                        toolRow(title: "回看上一词", subtitle: "查看刚刚已保存的单词与评分结果",
                                symbol: "arrow.uturn.backward", identifier: "study.scope.previous") {
                            showingScopeSheet = false
                            showingPreviousCard = true
                        }
                    }
                }
                .listRowBackground(palette.card.color)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(palette.background.color)
            .foregroundStyle(palette.textPrimary.color)
            .tint(palette.accentText.color)
            .navigationTitle("学习范围")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showingScopeSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    /// 底部「单词工具」弹层（对齐原型 `sheet('单词工具')`）：
    /// 6 项完整入口：①单词中心 ②查词 ③词书管理 ④词汇配对 ⑤语法练习 ⑥操作说明。
    private var toolsSheet: some View {
        NavigationStack {
            List {
                Section {
                    if hasWordsCenterEntry {
                        toolRow(title: "单词中心", subtitle: "今日学习、复习与词汇工具",
                                symbol: "square.grid.2x2", identifier: "study.tools.wordsCenter") {
                            showingTools = false
                            openWordsCenter()
                        }
                    }
                    toolRow(title: "查词", subtitle: "搜索单词、释义与发音",
                            symbol: "magnifyingglass", identifier: "study.tools.dictionary") {
                        openTool(.dictionary)
                    }
                    toolRow(title: "词书管理", subtitle: "选择词书、导入与词库管理",
                            symbol: "books.vertical", identifier: "study.tools.wordbook") {
                        openTool(.wordbook)
                    }
                    toolRow(title: "词汇配对", subtitle: "通过词义配对巩固记忆",
                            symbol: "rectangle.grid.2x2", identifier: "study.matching") {
                        openTool(.matching)
                    }
                    toolRow(title: "语法练习", subtitle: "浏览语法知识与练习",
                            symbol: "pencil.and.outline", identifier: "study.grammar") {
                        openTool(.grammar)
                    }
                    toolRow(title: "操作说明", subtitle: "查看翻面、听音、滑动切词与评分说明",
                            symbol: "eye", identifier: "study.help") {
                        showingTools = false
                        showingHelp = true
                    }
                }
                .listRowBackground(palette.card.color)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(palette.background.color)
            .foregroundStyle(palette.textPrimary.color)
            .tint(palette.accentText.color)
            .navigationTitle("单词工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showingTools = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// 底部弹层列表行：对齐原型 `.sheet .item { min-height: 53px }` 与 `40×40` 浅蓝图标底块。
    private func toolRow(title: String, subtitle: String, symbol: String,
                         identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Tokens.Spacing.sm) {
                sheetIconTile(symbol: symbol)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                        .foregroundStyle(palette.textPrimary.color)
                    Text(subtitle)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textSecondary.color)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 53)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
    }

    /// 弹层行左侧的 40×40 圆角图标底块：统一采用 Speaker `surfaceBlue` + `primary`。
    private func sheetIconTile(symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(palette.accentText.color)
            .frame(width: 40, height: 40)
            .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .accessibilityHidden(true)
    }

    private var hasWordsCenterEntry: Bool {
        onOpenWordsCenter != nil || hubs != nil
    }

    private func openWordsCenter() {
        dismissKeyboardSignal += 1
        if let onOpenWordsCenter {
            onOpenWordsCenter()
        } else if hubs != nil {
            toolPath.append(.wordsCenter)
        } else {
            showingTools = true
        }
    }

    private func openTool(_ destination: StudyToolDestination) {
        dismissKeyboardSignal += 1
        showingTools = false
        toolPath.append(destination)
    }

    @ViewBuilder
    private func toolDestinationView(_ destination: StudyToolDestination) -> some View {
        switch destination {
        case .wordsCenter:
            if let hubs {
                LearningHubView(hub: .words, dependencies: hubs)
            }
        case .dictionary:
            DictionaryLookupView(service: model.dictionaryService, showsTagBrowsing: true)
        case .wordbook:
            WordbookView(service: model.wordbookService)
        case .notebook:
            NotebookView(service: model.notebookService)
        case .matching:
            MatchingView(service: model.matchingService)
        case .grammar:
            GrammarView(service: model.grammarService)
        case .wordDetail(let wordID):
            DictionaryWordDetailView(wordID: wordID, service: model.dictionaryService)
        }
    }

    @ViewBuilder private var status: some View {
        if let message = model.errorMessage {
            HStack {
                Button { showingError = true } label: {
                    Label(message, systemImage: "exclamationmark.circle").lineLimit(1)
                }
                .accessibilityIdentifier("study.error")
                Spacer(minLength: 0)
                Button(model.hasPendingReview ? "重试原提交" : "重试") {
                    Task {
                        if model.hasPendingReview { await model.retryReview() }
                        else if model.mode == .spelling, model.firstAnswer != nil {
                            // 已冻结首次答案不允许刷新卡片；只重试首次判定或纠错，停留在结果态等待用户自评。
                            if model.spellingCheck == nil { await model.checkSpelling() }
                            else { await model.checkCorrection() }
                        } else if model.currentCard != nil { await model.retryCard() }
                        else { await model.load(scope: model.scope) }
                    }
                }
                .disabled(model.isSubmitting || model.isLoading || model.isPreparingCard)
            }
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
        } else if !model.schedulingEnabled {
            Text("自动调度未开启，当前仅可浏览。")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(palette.textSecondary.color)
        } else if model.showsOfflineStatusBar {
            offlineStatusBanner
        }
    }

    /// 紧凑离线与待同步评分状态条：
    /// 仅在离线练习、存在待同步评分、正在补传或有同步结果摘要时显示；
    /// 正常在线且待同步为 0 时完全不占位，保障小屏 375×667 布局测试零回归。
    private var offlineStatusBanner: some View {
        HStack(spacing: Tokens.Spacing.xs) {
            if model.isSyncingOfflineReviews {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: model.isOfflineMode ? "wifi.slash" : (model.pendingReviewCount > 0 ? "arrow.triangle.2.circlepath" : "checkmark.circle"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(model.syncNeedsManualRetry ? palette.error.color : palette.accentText.color)
                    .accessibilityHidden(true)
            }

            Text(offlineBannerText)
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .medium)
                .foregroundStyle(model.syncNeedsManualRetry ? palette.error.color : palette.textPrimary.color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: Tokens.Spacing.xxs)

            if model.pendingReviewCount > 0 {
                Button(model.syncNeedsManualRetry ? "重试同步" : "立即同步") {
                    Task { await model.syncPendingReviewsManually() }
                }
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                .foregroundStyle(palette.accentText.color)
                .disabled(!model.canSyncOfflineReviews)
                .accessibilityIdentifier("study.offline.sync")
            }
        }
        .padding(.horizontal, Tokens.Spacing.sm)
        .padding(.vertical, 6)
        .background(palette.surfaceBlue.color, in: RoundedRectangle(cornerRadius: Tokens.Radius.button, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.offline.status")
    }

    private var offlineBannerText: String {
        if model.isSyncingOfflineReviews {
            return "正在同步 \(model.pendingReviewCount) 条待传评分…"
        }
        if model.pendingReviewCount > 0 {
            if model.isOfflineMode {
                return "离线模式 · 待同步 \(model.pendingReviewCount) 条评分"
            }
            if let syncMessage = model.syncStatusMessage, model.syncNeedsManualRetry {
                return "待同步 \(model.pendingReviewCount) 条 · \(syncMessage)"
            }
            return "待同步 \(model.pendingReviewCount) 条评分，联网后自动补传"
        }
        if let notice = model.offlineNotice {
            return notice
        }
        return model.syncStatusMessage ?? "当前处于离线练习模式"
    }

    @ViewBuilder private func cardContent(size: CGSize) -> some View {
        if let card = model.currentCard {
            Group {
                if model.mode == .spelling {
                    SpellingCardView(model: model, dismissKeyboardSignal: dismissKeyboardSignal, navigate: navigate) {
                        // 旧卡在转场末尾才离开，不能用它的回调覆盖新卡的键盘状态。
                        if model.currentCard?.id == card.id { isSpellingEditing = $0 }
                    }
                } else {
                    // 只重新分配非沉浸正面限高后剩下的空白。外层仍按中心排版，底部多占用
                    // 两倍的留白就能把中心抬高相应距离；小屏最多用完空白，不压缩卡片或覆盖进度条。
                    // 沉浸和翻面均显示答案，不设限高也不增加留白；拼写走上面的独立分支。
                    let frontMaxHeight: CGFloat? = model.showsAnswer ? nil : 450
                    let spare = max(0, size.height - (frontMaxHeight ?? size.height))
                    StudyFlashcardView(
                        card: card, word: model.word, model: model, width: size.width,
                        isShowingPreviousCard: showingPreviousCard,
                        onOpenDefinition: { wordID in
                            openTool(.wordDetail(wordID: wordID))
                        },
                        navigate: navigate
                    )
                    .frame(maxHeight: frontMaxHeight)
                    .padding(.bottom, min(spare, 2 * Tokens.Flashcard.frontLift))
                }
            }
            .id(card.id)
            .transition(reduceMotion ? .identity : .studyCardTurn(direction: model.navigationDirection))
        } else if model.isLoading {
            AppStateView.loading(message: "正在读取学习队列…")
                .glassStateCard()
        } else if model.isComplete {
            if model.isOfflineMode && model.pendingReviewCount > 0 {
                AppStateView.empty(
                    symbol: "tray.and.arrow.up",
                    title: "已缓存闪卡暂存完成",
                    message: "当前有 \(model.pendingReviewCount) 条评分待同步，联网后将自动补传，也可手动立即同步。",
                    actionTitle: model.canSyncOfflineReviews ? "立即同步" : nil
                ) {
                    Task { await model.syncPendingReviewsManually() }
                }
                .glassStateCard()
                .accessibilityIdentifier("study.complete")
            } else {
                AppStateView.empty(
                    symbol: "checkmark.circle",
                    title: model.scope == .due ? "当前没有到期卡片" : "当前队列已完成",
                    message: "休息一下，稍后回来巩固记忆。"
                )
                .glassStateCard()
                .accessibilityIdentifier("study.complete")
            }
        } else if model.hasLoaded {
            AppStateView.empty(
                symbol: "rectangle.stack",
                title: "继续学习",
                message: "当前批次卡片已展示完毕，可继续读取后续学习队列。",
                actionTitle: "读取后续队列"
            ) {
                Task { await model.loadMore() }
            }
            .glassStateCard()
        }
    }

    private func navigate(_ direction: StudySwipeDirection) {
        guard model.canNavigate else { return }
        if direction == .previous, model.currentIndex == 0, model.lastCompletedCard != nil {
            showingPreviousCard = true
        } else {
            Task { await model.navigate(direction) }
        }
    }
}

/// 切词同时移动与绕 Y 轴转动，制造实体卡片翻入的透视；减少动态效果时调用方直接禁用转场。
private struct StudyCardTurn: ViewModifier {
    let angle: Double
    let offset: CGFloat

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0),
                              perspective: Tokens.Flashcard.perspective)
            .offset(x: offset)
            .opacity(angle == 0 ? 1 : 0)
    }
}

private extension AnyTransition {
    static func studyCardTurn(direction: StudySwipeDirection) -> AnyTransition {
        let sign: Double = direction == .next ? 1 : -1
        let identity = StudyCardTurn(angle: 0, offset: 0)
        return .asymmetric(
            insertion: .modifier(active: StudyCardTurn(angle: sign * -75, offset: CGFloat(sign * 90)), identity: identity),
            removal: .modifier(active: StudyCardTurn(angle: sign * 75, offset: CGFloat(sign * -90)), identity: identity)
        )
    }
}

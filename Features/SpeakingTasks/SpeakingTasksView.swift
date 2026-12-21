import Combine
import SwiftUI

/// 口语任务卡片的纯展示模型：负责把后端返回的原始任务行整理成卡片所需文案。
/// 抽成纯值类型后，既方便界面直接使用，也能在 XCTest 中直接断言边界情况。
struct SpeakingTaskCardPresentation: Equatable {
    /// 卡片预览与「参考回答」朗读共用的首条有效英文参考句型；若任务没有有效句型则为 nil。
    let primaryPattern: String?
    /// 紧凑单行状态摘要，完整保留“历史待加载 / 已完成次数 / 最近自评”的真实业务口径。
    let statusSummary: String

    /// 是否可以点击朗读参考回答。
    var canReadPattern: Bool { primaryPattern != nil }

    init(row: SpeakingTaskRow) {
        self.primaryPattern = Self.firstNonEmptyPattern(in: row.task.patterns)
        self.statusSummary = "\(row.completionText) · \(row.ratingText)"
    }

    /// 从句型列表中选出第一条去掉首尾空白后仍有内容的句型，避免把空行当成参考回答展示或朗读。
    static func firstNonEmptyPattern(in patterns: [String]) -> String? {
        for pattern in patterns {
            let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }
}

/// 列表页共用的「参考回答」朗读协调器。
/// 职责：
/// 1. 整个口语任务列表共用同一个 TTSReadingModel，避免多张卡片同时出声。
/// 2. 进页时不主动发 TTS 能力探测请求；等到用户首次点击「参考回答」再懒查询一次能力。
/// 3. 点击同一任务再次停止，点击另一任务先停后播，离页或应用退到后台时立即停播。
@MainActor
final class SpeakingTaskAudioCoordinator: ObservableObject {
    let reading: TTSReadingModel
    /// 当前正在准备或正在朗读的任务 ID；空闲时为 nil。
    @Published private(set) var activeTaskID: String?
    /// 首次懒查能力尚未返回时为 true，让按钮提前反馈“可停止”的状态。
    @Published private(set) var isPreparing = false
    /// 同步自底层 TTSReadingModel 的朗读状态，方便 SwiftUI 视图自动刷新。
    @Published private(set) var isReading = false
    /// 同步自底层 TTSReadingModel 的能力检查状态。
    @Published private(set) var isChecking = false
    /// 同步自底层 TTSReadingModel 的柔和提示信息（例如回落系统朗读或登录失效）。
    @Published private(set) var notice: String?

    /// 标记本会话是否已完成过一次能力检查，避免每次点击「参考回答」都重复发请求。
    private var hasCheckedCapability = false
    /// 持有首次懒查能力的异步任务，便于用户取消、切换任务或离开页面时及时中止。
    private var prepareTask: Task<Void, Never>?
    /// 保存 Combine 订阅句柄，随协调器生命周期自动释放。
    private var cancellables: Set<AnyCancellable> = []

    init(reading: TTSReadingModel) {
        self.reading = reading
        self.isReading = reading.isReading
        self.isChecking = reading.isChecking
        self.notice = reading.notice
        bindReadingState()
    }

    convenience init(service: TTSService) {
        self.init(reading: TTSReadingModel(service: service))
    }

    /// 判断指定任务卡片当前是否处于“准备中或正在朗读”状态，用来切换「参考回答 / 停止」图标和文字。
    func isActive(taskID: String) -> Bool {
        activeTaskID == taskID && (isReading || isPreparing)
    }

    /// 点击卡片左侧「参考回答」按钮时调用：已在朗读本任务则停止，否则切换并开始朗读。
    func toggle(taskID: String, pattern: String?) {
        if isActive(taskID: taskID) {
            stop()
            return
        }
        play(taskID: taskID, pattern: pattern)
    }

    /// 异步版本，供单元测试等待首次懒查能力并启动朗读后精准断言状态。
    func toggleAndWait(taskID: String, pattern: String?) async {
        toggle(taskID: taskID, pattern: pattern)
        await prepareTask?.value
    }

    /// 停止当前朗读并取消尚未完成的能力检查任务。
    /// 注意：这里只调用 reading.stop() 而不调用 deactivate()，保证从详情页 pop 返回列表后仍可直接朗读。
    func stop() {
        prepareTask?.cancel()
        prepareTask = nil
        isPreparing = false
        activeTaskID = nil
        reading.stop()
    }

    /// 用户点击「重试朗读服务」时显式重新查询一次服务端 TTS 能力。
    func retryCapability() async {
        stop()
        await reading.refreshCapability()
        hasCheckedCapability = true
    }

    private func play(taskID: String, pattern: String?) {
        guard let trimmed = pattern?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return
        }
        // 切换任务前先停止旧朗读并取消旧的懒查任务，防止两个任务的回调互相覆盖。
        stop()

        if reading.configured || hasCheckedCapability {
            startReadingNow(taskID: taskID, text: trimmed)
            return
        }

        // 首次点击「参考回答」时再触发能力查询，确保进列表页只发任务和历史两个业务请求。
        activeTaskID = taskID
        isPreparing = true
        prepareTask = Task { [weak self] in
            guard let self = self else { return }
            await self.reading.refreshCapability()
            guard !Task.isCancelled, self.activeTaskID == taskID else { return }
            self.isPreparing = false
            self.hasCheckedCapability = true
            self.prepareTask = nil
            self.startReadingNow(taskID: taskID, text: trimmed)
        }
    }

    private func startReadingNow(taskID: String, text: String) {
        // 先触发底层朗读再写入 activeTaskID：TTSReadingModel.read 内部会先调用一次 stop()，
        // 避免该前置 stop() 触发的 isReading = false 回调把刚选中的任务 ID 清空。
        reading.read(sentences: [(index: 0, text: text)], lookAhead: false)
        // 若因权限失效等原因未能进入播放态，不标记激活任务，避免按钮卡在「停止」。
        activeTaskID = reading.isReading ? taskID : nil
    }

    private func bindReadingState() {
        reading.$isReading.sink { [weak self] value in
            guard let self = self else { return }
            let wasReading = self.isReading
            self.isReading = value
            // 仅在“正在播放 -> 停止”的自然结束或异常中止转换时复位任务高亮，避免初始/重复 false 误清。
            if wasReading && !value && !self.isPreparing {
                self.activeTaskID = nil
            }
        }.store(in: &cancellables)

        reading.$isChecking.sink { [weak self] value in
            self?.isChecking = value
        }.store(in: &cancellables)

        reading.$notice.sink { [weak self] value in
            self?.notice = value
        }.store(in: &cancellables)
    }
}

/// 复用聊天页或聚合入口已有的 NavigationStack；任务和历史服务保持原样，不新增 Tab。
/// 布局与交互严格对齐原型 speaking 页，色彩与字号全部使用 Speaker 设计令牌。
@MainActor
struct SpeakingTasksView: View {
    @StateObject private var model: SpeakingTasksModel
    @StateObject private var audio: SpeakingTaskAudioCoordinator
    /// 可选回调：供对话入口透传，在详情页将参考句型带入聊天输入框；默认 nil 不影响原有调用方。
    private let onStartChat: ((String) -> Void)?
    @Environment(\.scenePhase) private var scenePhase

    init(service: SpeakingTasksService, onStartChat: ((String) -> Void)? = nil) {
        _model = StateObject(wrappedValue: SpeakingTasksModel(service: service))
        _audio = StateObject(wrappedValue: SpeakingTaskAudioCoordinator(service: service.ttsService))
        self.onStartChat = onStartChat
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                // 顶部单行引导语：对齐原型 `.sub.small`（约 13pt），使用 textTertiary 确保浅深色对比度。
                Text("先听参考表达，再进入对应场景练习。")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textTertiary)

                if let ttsNotice = audio.notice {
                    ttsNoticeCard(ttsNotice)
                }

                if let message = model.tasksError {
                    errorStateCard(title: "无法加载口语任务", message: message)
                }
                if let message = model.historyError {
                    errorStateCard(title: "完成历史同步失败", message: message)
                }

                if (model.isLoading || model.isLoadingHistory) && model.tasks.isEmpty {
                    loadingStateCard
                } else if model.isLoading || model.isLoadingHistory {
                    ProgressView("正在更新口语任务与完成记录…")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .padding(.vertical, Tokens.Spacing.xxs)
                }

                if model.hasLoadedTasks && model.tasks.isEmpty && model.tasksError == nil {
                    emptyStateCard
                }

                // 按服务端返回顺序分组展示，每组由原型 `.section` 标题和若干 `.card.col` 卡片组成。
                ForEach(model.categories) { category in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        HStack {
                            Text(category.name)
                                .designFont(Tokens.Typography.titleSmall.size, relativeTo: .title3, weight: .bold)
                                .foregroundStyle(Tokens.Colors.textPrimary)
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 45, alignment: .leading)
                        .padding(.horizontal, 2)
                        .padding(.top, Tokens.Spacing.xs)

                        ForEach(category.tasks) { row in
                            taskCard(for: row)
                        }
                    }
                }

                // 历史接口最多返回 100 条，放至列表底部保留口径透明，不挤占首屏内容空间。
                Text("完成次数按已加载的历史记录统计，可查看最近 100 条记录。")
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .padding(.top, Tokens.Spacing.xs)
            }
            // 对齐原型 `.scroll { padding: 8px 16px 14px }`。
            .padding(.top, Tokens.Spacing.xs)
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.bottom, 14)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle("口语任务")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                // 把「完成历史」入口收拢到导航栏右侧 44×44 工具栏按钮，让首屏直接聚焦口语任务卡片。
                NavigationLink {
                    SpeakingTaskHistoryView(model: model)
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("完成历史")
                .accessibilityIdentifier("speakingTasks.history")
            }
        }
        .refreshable { await model.refresh() }
        // 进页仅刷新任务目录与完成历史，绝不提前发 TTS 或聊天请求。
        .task { await model.refresh() }
        .onDisappear { audio.stop() }
        .onChange(of: scenePhase) { phase in
            if phase != .active { audio.stop() }
        }
    }

    /// 单个口语任务卡片：对齐原型 `.card.col` 纵向结构（标题状态 -> 场景简述 -> 英文参考句型 -> 双操作行）。
    private func taskCard(for row: SpeakingTaskRow) -> some View {
        let presentation = SpeakingTaskCardPresentation(row: row)
        let isPlaying = audio.isActive(taskID: row.id)

        return VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                Text(row.task.title)
                    .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                Text(presentation.statusSummary)
                    .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }

            Text(row.task.scenario)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .lineLimit(3)

            if let primaryPattern = presentation.primaryPattern {
                Text(primaryPattern)
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .bold)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // 底部双操作行：左侧直读参考回答，右侧浅蓝撑满按钮进入详情练习与自评。
            HStack(spacing: 10) {
                Button {
                    audio.toggle(taskID: row.id, pattern: presentation.primaryPattern)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isPlaying ? "stop.fill" : "speaker.wave.2")
                        Text(isPlaying ? "停止" : "参考回答")
                    }
                    .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline, weight: .medium)
                    .foregroundStyle(presentation.canReadPattern ? Tokens.Colors.primary : Tokens.Colors.textTertiary)
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                    .padding(.horizontal, Tokens.Spacing.xxs)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!presentation.canReadPattern)
                .accessibilityLabel(isPlaying ? "停止朗读参考回答" : "朗读参考回答")
                .accessibilityIdentifier("speakingTasks.play.\(row.id)")

                NavigationLink {
                    SpeakingTaskDetailView(
                        model: model.detail(for: row.task),
                        store: model,
                        onStartChat: onStartChat
                    )
                } label: {
                    HStack(spacing: Tokens.Spacing.xs) {
                        Text("开始练习")
                        Image(systemName: "arrow.right")
                            .font(.subheadline.weight(.semibold))
                    }
                    .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body, weight: .semibold)
                    .foregroundStyle(Tokens.Colors.primary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .padding(.horizontal, Tokens.Spacing.sm)
                    .background(
                        Tokens.Colors.surfaceBlue,
                        in: RoundedRectangle(cornerRadius: Tokens.Radius.button)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.button))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("speakingTasks.task.\(row.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    /// 朗读服务异常提示卡：柔和提醒并提供手动重试，不阻断用户继续浏览或进入详情。
    private func ttsNoticeCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(message)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textTertiary)
            Button("重试朗读服务") {
                Task { await audio.retryCapability() }
            }
            .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline, weight: .medium)
            .foregroundStyle(Tokens.Colors.primary)
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .disabled(audio.isChecking)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    /// 居中加载态卡片：对齐原型 `.empty`（minHeight 230）的视觉节奏。
    private var loadingStateCard: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            ProgressView()
                .tint(Tokens.Colors.primary)
            Text("正在读取口语任务与完成记录…")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(Tokens.Colors.textTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 230)
        .speakerCard()
    }

    /// 居中空态卡片：对齐原型 `.empty` 的 60×60 图标块 + 粗体标题 + 次级说明 + 次级重试按钮。
    private var emptyStateCard: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            Image(systemName: "mic")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Tokens.Colors.primary)
                .frame(width: 60, height: 60)
                .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: 20))
                .accessibilityHidden(true)
            Text("暂无口语任务")
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .accessibilityIdentifier("speakingTasks.empty")
            Text("下拉刷新或稍后重试加载。")
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .multilineTextAlignment(.center)
            Button("重试加载") { Task { await model.refresh() } }
                .buttonStyle(.appSecondary)
                .disabled(model.isLoading || model.isLoadingHistory)
        }
        .frame(maxWidth: .infinity, minHeight: 230)
        .speakerCard()
    }

    /// 错误态卡片：使用 Speaker 错误色明确提示问题，并提供统一的次级重试按钮。
    private func errorStateCard(title: String, message: String) -> some View {
        VStack(spacing: Tokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Tokens.Colors.error)
                .frame(width: 60, height: 60)
                .background(Tokens.Colors.surfaceBlue, in: RoundedRectangle(cornerRadius: 20))
                .accessibilityHidden(true)
            Text(title)
                .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
            Text(message)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(Tokens.Colors.error)
                .multilineTextAlignment(.center)
            Button("重试加载") { Task { await model.refresh() } }
                .buttonStyle(.appSecondary)
                .disabled(model.isLoading || model.isLoadingHistory)
        }
        .frame(maxWidth: .infinity)
        .speakerCard()
    }
}

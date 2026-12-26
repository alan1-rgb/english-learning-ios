import SwiftUI

/// 对话 Tab 专用的值类型二级路由：
/// 将历史对话详情页和「口语任务」入口全部纳入同一个 `NavigationStack(path:)` 管控，
/// 彻底消除无 `value` 的 `NavigationLink`，从而只需清空 `path` 即可退回「AI 聊天」根页。
private enum ChatRoute: Hashable {
    case conversation(String)
    case speakingTasks
}

/// 对话 Tab 的一级页面（对应原型 `conversations` 页）：只管理列表与导航，
/// 创建成功后仍由详情页通过 GET 读取正式历史。
@MainActor
struct ChatView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @StateObject private var model: ChatListModel
    @Environment(\.appUndoToast) private var undoToast
    @State private var path: [ChatRoute] = []
    @State private var showsCreation = false
    @State private var createdConversationId: String?
    // 非空时表示从详情页切场景；创建成功后替换当前导航目的地，旧会话仍留在列表。
    @State private var switchingScenarioID: String?
    private let service: ChatService
    // 口语任务和聊天属于同一次登录；把服务保存在页面属性中，避免每次计算 body 都重新创建。
    private let speakingTasksService: SpeakingTasksService

    // 从练习中心进入时复用首页的栈；没有当前对话时保留现有列表及其空态。
    private let fromPractice: Bool
    @State private var practiceID: String?
    /// 外部根 Tab 重置递增信号（默认 0 保持单测 `ChatView(service:)` 零改动兼容）：
    /// 变化时在原 NavigationStack 上清空二级路径并收起新建弹层，不再销毁重建导航栈。
    private let resetSignal: Int

    init(
        service: ChatService,
        shared: ChatListModel? = nil,
        fromPractice: Bool = false,
        conversationID: String? = nil,
        resetSignal: Int = 0
    ) {
        self.fromPractice = fromPractice
        _practiceID = State(initialValue: conversationID)
        self.service = service
        self.resetSignal = resetSignal
        speakingTasksService = SpeakingTasksService(client: service.client)
        _model = StateObject(wrappedValue: shared ?? ChatListModel(service: service))
    }

    var body: some View {
        // 使用单一稳定的 ZStack 承载条件分支，确保 .sheet 和 .alert 始终挂在同一容器节点上，
        // 不会因为练习中心切换 practiceID 而被重新挂载或丢失 onDismiss 回调。
        // 1. 从练习中心进入（fromPractice == true）时，复用外层首页的导航栈，避免嵌套两层 NavigationStack 引发返回错乱；
        // 2. 从底部「对话」Tab 进入（fromPractice == false）时，使用独立的单一永久 NavigationStack 并隐藏系统导航栏，展示 P3 单行大标题页头。
        ZStack {
            if fromPractice {
                if let id = practiceID {
                    // 会话详情页 ChatHistoryView 自带顶部页头并声明 .toolbar(.hidden, for: .navigationBar)，
                    // 外层不再重复叠加 .visible，避免同一页面出现导航栏显隐冲突。
                    conversation(id)
                } else {
                    // 练习中心无当前会话或切回列表时，显式声明系统返回栏可见，保证导航栏状态一致。
                    conversationListScreen
                        .toolbar(.visible, for: .navigationBar)
                }
            } else {
                NavigationStack(path: $path) {
                    conversationListScreen
                        // 对话 Tab 一级页使用原型单行大标题页头，隐藏系统导航栏，避免标题和 `+` 按钮拆成两行多占高度。
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: ChatRoute.self) { route in
                            switch route {
                            case .conversation(let id):
                                conversation(id)
                            case .speakingTasks:
                                // 口语任务页本身使用系统导航栏标题与返回按钮，进入时恢复导航栏可见。
                                SpeakingTasksView(service: speakingTasksService)
                                    .toolbar(.visible, for: .navigationBar)
                            }
                        }
                }
            }
        }
        .onChange(of: resetSignal) { _ in
            // 仅对话 Tab 独立栈响应根 Tab 重置信号；练习中心复用首页栈，由 HomeNavigationState 统一管理。
            guard !fromPractice else { return }
            if !path.isEmpty {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    path.removeAll()
                }
            }
            if showsCreation { showsCreation = false }
        }
        .sheet(isPresented: $showsCreation, onDismiss: openCreatedConversation) {
            ChatCreationView(model: model, currentScenarioID: switchingScenarioID) { detail in
                createdConversationId = detail.id
                showsCreation = false
            }
        }
        .alert("删除失败", isPresented: Binding(
            get: { model.deletionMessage != nil },
            set: { if !$0 { model.deletionMessage = nil } }
        )) {
            Button("知道了", role: .cancel) { model.deletionMessage = nil }
        } message: {
            Text(model.deletionMessage ?? "")
        }
    }

    /// 聊天列表主界面（大标题页头 + 分组列表）：对话 Tab 与练习中心共用同一套 P3 视觉布局与首次加载逻辑。
    private var conversationListScreen: some View {
        VStack(spacing: 0) {
            bigHeader
            conversationList
        }
        .appPageCanvas()
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        // 与现有目录一致：首次读取独立完成，切 Tab 不会把正在检查的能力留在半途。
        .onAppear { Task { await model.refresh() } }
    }

    /// 构造指定会话的详情页，并在打开时把当前会话 ID 记录到共享列表模型，供首页/练习中心继续上次对话。
    private func conversation(_ id: String) -> some View {
        // 列表保存每个会话模型，返回再进入时仍能重放尚未确认的原请求。
        ChatHistoryView(model: model.history(id: id), service: service, switchScenario: {
            switchingScenarioID = model.history(id: id).conversation?.scenarioId
            showsCreation = true
        }, newConversation: {
            // 新会话与切场景都复用创建页；普通新建不预选旧场景。
            switchingScenarioID = nil
            showsCreation = true
        }, showHistory: {
            // 历史入口回到已有列表，不叠加另一套导航栈或加载相同会话两次。
            if fromPractice { practiceID = nil } else { path = [] }
        })
        // 场景切换会在同一个导航层替换会话 ID；显式换身份，避免 StateObject 沿用旧历史。
        .id(id)
        .onAppear { model.didOpenConversation(id) }
    }

    /// 原型单行大标题页头（`.bighead`）：左侧加粗大标题「AI 聊天」，右侧 44×44 新建 `+` 按钮。
    private var bigHeader: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
            Text("AI 聊天")
                .designFont(26, relativeTo: .title, weight: .bold)
                .kerning(-0.8)
                .foregroundStyle(palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button {
                switchingScenarioID = nil
                showsCreation = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(model.canOpenCreation
                                     ? palette.accentText.color
                                     : palette.textPrimary.color.opacity(0.35))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canOpenCreation)
            .accessibilityLabel("新建对话")
            .accessibilityIdentifier("chat.create")
        }
        // 右侧内边距 10pt（18 - 8）对应原型的 `margin-right: -8px`，让 44pt 命中区的图标视觉上与内容右边对齐。
        .padding(.top, 5)
        .padding(.bottom, 10)
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .background(palette.background.color)
    }

    /// 主体列表保留原生 `List(.insetGrouped)`，从而原生保留下拉刷新与左滑删除交互。
    private var conversationList: some View {
        List {
            // 分组 1：独立「口语任务」入口卡片，固定放在顶部，不受对话为空或 AI 未配置影响。
            Section {
                speakingTasksRowLink
                    .listRowBackground(palette.card.color)
                    .listRowSeparatorTint(palette.border.color)
                    .accessibilityIdentifier("chat.speakingTasks")
            }

            // 能力检查提示（例如服务未配置或正在检查）作为独立卡片展示，不遮挡口语任务。
            if let message = model.capabilityMessage {
                Section {
                    ChatCapabilityNotice(message: message, isChecking: model.isCheckingCapabilities) {
                        Task { await model.refreshCapabilities() }
                    }
                    .listRowBackground(palette.card.color)
                }
            }

            // 分组 2：「最近对话」分区头（带右侧「新建 ›」快捷入口）与历史会话卡片列表。
            Section {
                ForEach(model.visibleConversations) { conversation in
                    conversationRow(conversation)
                }
                if let message = model.errorMessage {
                    AppStateView.error(
                        symbol: "exclamationmark.bubble",
                        title: "对话列表加载失败",
                        message: message,
                        actionTitle: "重试加载",
                        isRetrying: model.isLoading,
                        inCard: false,
                        compact: !model.visibleConversations.isEmpty
                    ) {
                        Task { await model.refreshConversations() }
                    }
                    .listRowBackground(palette.card.color)
                } else if !model.hasLoaded || model.isLoading {
                    AppStateView.loading(
                        message: "正在读取对话…",
                        inCard: false,
                        compact: !model.visibleConversations.isEmpty
                    )
                    .listRowBackground(palette.card.color)
                } else if model.visibleConversations.isEmpty {
                    AppStateView.empty(
                        symbol: "bubble.left.and.bubble.right",
                        title: "暂无对话",
                        message: "选择一个日常情景，开始和 AI 练习英语对话。",
                        actionTitle: "新建对话",
                        actionDisabled: !model.canOpenCreation,
                        inCard: false
                    ) {
                        switchingScenarioID = nil
                        showsCreation = true
                    }
                    .listRowBackground(palette.card.color)
                }
            } header: {
                recentSectionHeader
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(palette.background.color)
        .refreshable { await model.refresh() }
    }

    /// 「最近对话」分区头：左标题 + 右侧「新建 ›」快捷入口，满足 44pt 最小点击高度。
    private var recentSectionHeader: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
            Text("最近对话")
                .designFont(18, relativeTo: .headline, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
            Spacer(minLength: 0)
            Button {
                switchingScenarioID = nil
                showsCreation = true
            } label: {
                HStack(spacing: 3) {
                    Text("新建")
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                }
                .designFont(Tokens.Typography.labelSize, relativeTo: .subheadline, weight: .medium)
                .foregroundStyle(model.canOpenCreation
                                 ? palette.accentText.color
                                 : palette.textPrimary.color.opacity(0.35))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canOpenCreation)
            .accessibilityIdentifier("chat.create.section")
        }
        .textCase(nil)
        .frame(minHeight: 45)
        .listRowInsets(EdgeInsets(
            top: 6, leading: Tokens.CompactList.pageGutter, bottom: 2, trailing: Tokens.CompactList.pageGutter
        ))
    }

    /// 对话行外侧由原生 List 提供 12pt gutter 与 12pt 行间隔；此处只负责行内 padding。
    private func conversationRowContent(_ conversation: ChatConversationSummary) -> some View {
        ChatConversationRowContent(conversation: conversation)
    }

    /// 口语任务入口行：
    /// - 对话 Tab（`fromPractice == false`）使用值类型 `ChatRoute.speakingTasks`，完全受 `path` 管控，点底栏可一键回到根页；
    /// - 练习中心（`fromPractice == true`）复用外层首页栈，保持直接推入 `SpeakingTasksView` 的既有行为。
    @ViewBuilder
    private var speakingTasksRowLink: some View {
        if fromPractice {
            NavigationLink {
                SpeakingTasksView(service: speakingTasksService)
                    .toolbar(.visible, for: .navigationBar)
            } label: {
                speakingTasksRowContent
            }
        } else {
            NavigationLink(value: ChatRoute.speakingTasks) {
                speakingTasksRowContent
            }
        }
    }

    private var speakingTasksRowContent: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            ChatIconTile(systemName: "mic.fill")
            VStack(alignment: .leading, spacing: 3) {
                Text("口语任务")
                    .fontWeight(.bold)
                    .foregroundStyle(palette.textPrimary.color)
                Text("跟着情景例句练习")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .padding(.vertical, 4)
    }

    /// 根据进入方式返回单条对话行的点击载体，让外层列表行样式与左滑删除直接作用于单个行视图。
    @ViewBuilder
    private func conversationRowLink(_ conversation: ChatConversationSummary) -> some View {
        if fromPractice {
            Button {
                practiceID = conversation.id
            } label: {
                HStack(spacing: Tokens.Spacing.xs) {
                    conversationRowContent(conversation)
                    // 手动补上与原生列表行一致的右侧推进指示箭头，保持视觉统一。
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.color.opacity(0.3))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: ChatRoute.conversation(conversation.id)) {
                conversationRowContent(conversation)
            }
        }
    }

    /// 单条历史对话行：
    /// - 对话 Tab 下使用原生 `NavigationLink(value:)` 压入本页导航栈；
    /// - 练习中心复用外层导航栈时改用 `Button` 切换 `practiceID`，避免触发外层未注册 `String` 路由。
    private func conversationRow(_ conversation: ChatConversationSummary) -> some View {
        conversationRowLink(conversation)
            // 每条对话形成独立的紧凑卡片；上下各 6pt 共同形成 12pt 分组间距。
            .listRowInsets(EdgeInsets(
                top: Tokens.CompactList.groupSpacing / 2,
                leading: Tokens.CompactList.pageGutter,
                bottom: Tokens.CompactList.groupSpacing / 2,
                trailing: Tokens.CompactList.pageGutter
            ))
            .listRowBackground(
                RoundedRectangle(cornerRadius: Tokens.CompactList.cardRadius, style: .continuous)
                    .fill(palette.card.color)
            )
            .listRowSeparatorTint(palette.border.color)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // 不用 destructive role：避免 SwiftUI 自动消行早于撤销/网络确认。
            // 接入 5 秒 AppUndoToast：先乐观隐藏行，窗口内点「撤销」原位恢复，到期再发 DELETE；
            // 若在孤立预览/单测中无根层 Toast 宿主，安全回退到原有立即删除路径。
            Button {
                requestDeleteConversation(conversation)
            } label: {
                Label(model.deletingIDs.contains(conversation.id) ? "正在删除…" : "删除",
                      systemImage: "trash")
            }
            .tint(palette.error.color)
            .disabled(model.deletingIDs.contains(conversation.id))
            .accessibilityIdentifier("chat.delete.\(conversation.id)")
        }
    }

    /// 发起可撤销的对话删除：5 秒内可撤销恢复，到期提交真实 DELETE 并在失败时自动恢复行与提示错误。
    private func requestDeleteConversation(_ conversation: ChatConversationSummary) {
        guard let undoToast else {
            Task { await model.deleteConversation(id: conversation.id) }
            return
        }
        guard model.stageDeletion(id: conversation.id) != nil else { return }
        let conversationID = conversation.id
        undoToast.showUndo("已删除对话「\(conversation.title)」") {
            model.undoStagedDeletion(id: conversationID)
        } onCommit: {
            Task { @MainActor in
                let deleted = await model.commitStagedDeletion(id: conversationID)
                if !deleted {
                    // 网络失败时模型已解除暂藏恢复原行，同时清掉旧弹窗并改用 3 秒轻提示告知原因。
                    let reason = model.deletionMessage ?? "删除对话失败，已恢复原对话。"
                    model.deletionMessage = nil
                    undoToast.showError(reason)
                }
            }
        }
    }

    private func openCreatedConversation() {
        guard let id = createdConversationId else { return }
        createdConversationId = nil
        // 等 sheet 完成退出再压入导航栈，避免两个系统转场同时争用展示状态。
        if fromPractice {
            practiceID = id
        } else if switchingScenarioID != nil {
            path = [.conversation(id)]
        } else {
            path.append(.conversation(id))
        }
        switchingScenarioID = nil
        Task { await model.refreshConversations() }
    }
}

/// 单条历史对话内容。44pt 基础行高由标题和 40pt 图标决定，额外留白只放在行内，
/// 不缩小原有图标，也不改变聊天气泡及对话详情排版。
struct ChatConversationRowContent: View {
    @Environment(\.appPalette) private var palette
    let conversation: ChatConversationSummary

    var body: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            ChatIconTile(systemName: "bubble.left.and.bubble.right")
                .uiLayoutProbe("chat.conversation.icon")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                    Text(conversation.title)
                        .fontWeight(.bold)
                        .foregroundStyle(palette.textPrimary.color)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ChatTimestamp.text(conversation.updatedAt))
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
                }
                Text(conversation.scenario)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
                    .lineLimit(2)
            }
        }
        .frame(minHeight: 44, alignment: .leading)
        .padding(.horizontal, Tokens.CompactList.rowPadding)
        .padding(.vertical, Tokens.Spacing.xs)
        .uiLayoutProbe("chat.conversation.row")
    }
}

/// 两个入口共用相同能力提示，但不把“无法检查”误报成“AI 一定没有配置”。
struct ChatCapabilityNotice: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    let message: String
    let isChecking: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(message)
                .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
            if isChecking {
                ProgressView()
            } else {
                Button("重新检查服务", action: retry)
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
    }
}

import SwiftUI

/// 对话 Tab 的一级页面（对应原型 `conversations` 页）：只管理列表与导航，
/// 创建成功后仍由详情页通过 GET 读取正式历史。
@MainActor
struct ChatView: View {
    @StateObject private var model: ChatListModel
    @State private var path: [String] = []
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

    init(service: ChatService, shared: ChatListModel? = nil, fromPractice: Bool = false, conversationID: String? = nil) {
        self.fromPractice = fromPractice
        _practiceID = State(initialValue: conversationID)
        self.service = service
        speakingTasksService = SpeakingTasksService(client: service.client)
        _model = StateObject(wrappedValue: shared ?? ChatListModel(service: service))
    }

    var body: some View {
        // 使用单一稳定的 ZStack 承载条件分支，确保 .sheet 和 .alert 始终挂在同一容器节点上，
        // 不会因为练习中心切换 practiceID 而被重新挂载或丢失 onDismiss 回调。
        // 1. 从练习中心进入（fromPractice == true）时，复用外层首页的导航栈，避免嵌套两层 NavigationStack 引发返回错乱；
        // 2. 从底部「对话」Tab 进入（fromPractice == false）时，使用独立的 NavigationStack 并隐藏系统导航栏，展示 P3 单行大标题页头。
        ZStack {
            if fromPractice {
                if let id = practiceID {
                    conversation(id)
                } else {
                    // 练习中心无当前会话或切回列表时保留外层系统返回栏，不额外隐藏导航栏。
                    conversationListScreen
                }
            } else {
                NavigationStack(path: $path) {
                    conversationListScreen
                        // 对话 Tab 一级页使用原型单行大标题页头，隐藏系统导航栏，避免标题和 `+` 按钮拆成两行多占高度。
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: String.self) { id in
                            conversation(id)
                        }
                }
            }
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
        .background(Tokens.Colors.background)
        .tint(Tokens.Colors.primary)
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
                .foregroundStyle(Tokens.Colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button {
                switchingScenarioID = nil
                showsCreation = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(model.canOpenCreation
                                     ? Tokens.Colors.primary
                                     : Tokens.Colors.textPrimary.opacity(0.35))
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
        .background(Tokens.Colors.background)
    }

    /// 主体列表保留原生 `List(.insetGrouped)`，从而原生保留下拉刷新与左滑删除交互。
    private var conversationList: some View {
        List {
            // 分组 1：独立「口语任务」入口卡片，固定放在顶部，不受对话为空或 AI 未配置影响。
            Section {
                NavigationLink {
                    // 口语任务页本身使用系统导航栏标题与返回按钮，进入时恢复导航栏可见。
                    SpeakingTasksView(service: speakingTasksService)
                        .toolbar(.visible, for: .navigationBar)
                } label: {
                    HStack(spacing: Tokens.Spacing.sm) {
                        ChatIconTile(systemName: "mic.fill")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("口语任务")
                                .fontWeight(.bold)
                                .foregroundStyle(Tokens.Colors.textPrimary)
                            Text("跟着情景例句练习")
                                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
                        }
                    }
                    .frame(minHeight: 44, alignment: .leading)
                    .padding(.vertical, 4)
                }
                .listRowBackground(Tokens.Colors.card)
                .listRowSeparatorTint(Tokens.Colors.border)
                .accessibilityIdentifier("chat.speakingTasks")
            }

            // 能力检查提示（例如服务未配置或正在检查）作为独立卡片展示，不遮挡口语任务。
            if let message = model.capabilityMessage {
                Section {
                    ChatCapabilityNotice(message: message, isChecking: model.isCheckingCapabilities) {
                        Task { await model.refreshCapabilities() }
                    }
                    .listRowBackground(Tokens.Colors.card)
                }
            }

            // 分组 2：「最近对话」分区头（带右侧「新建 ›」快捷入口）与历史会话卡片列表。
            Section {
                ForEach(model.conversations) { conversation in
                    conversationRow(conversation)
                }
                if let message = model.errorMessage {
                    emptyStateCard(
                        icon: "exclamationmark.bubble",
                        title: "对话列表加载失败",
                        subtitle: message,
                        actionTitle: "重试加载",
                        isDisabled: model.isLoading
                    ) {
                        Task { await model.refreshConversations() }
                    }
                    .listRowBackground(Tokens.Colors.card)
                } else if !model.hasLoaded || model.isLoading {
                    HStack {
                        Spacer()
                        ProgressView("正在读取对话…")
                            .padding(.vertical, Tokens.Spacing.xl)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                } else if model.conversations.isEmpty {
                    emptyStateCard(
                        icon: "bubble.left.and.bubble.right",
                        title: "暂无对话",
                        subtitle: "选择一个日常情景，开始和 AI 练习英语对话。",
                        actionTitle: "新建对话",
                        isDisabled: !model.canOpenCreation
                    ) {
                        switchingScenarioID = nil
                        showsCreation = true
                    }
                    .listRowBackground(Tokens.Colors.card)
                }
            } header: {
                recentSectionHeader
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .refreshable { await model.refresh() }
    }

    /// 「最近对话」分区头：左标题 + 右侧「新建 ›」快捷入口，满足 44pt 最小点击高度。
    private var recentSectionHeader: some View {
        HStack(alignment: .center, spacing: Tokens.Spacing.xs) {
            Text("最近对话")
                .designFont(18, relativeTo: .headline, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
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
                                 ? Tokens.Colors.primary
                                 : Tokens.Colors.textPrimary.opacity(0.35))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canOpenCreation)
            .accessibilityIdentifier("chat.create.section")
        }
        .textCase(nil)
        .frame(minHeight: 45)
        .listRowInsets(EdgeInsets(top: 6, leading: 2, bottom: 2, trailing: 2))
    }

    /// 单条历史对话行的主体视觉内容：左侧 40×40 图标块 + 中间标题/场景说明/更新时间。
    private func conversationRowContent(_ conversation: ChatConversationSummary) -> some View {
        HStack(spacing: Tokens.Spacing.sm) {
            ChatIconTile(systemName: "bubble.left.and.bubble.right")
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.xs) {
                    Text(conversation.title)
                        .fontWeight(.bold)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ChatTimestamp.text(conversation.updatedAt))
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
                }
                // 后端列表接口仅提供 scenario，这里直接展示真实场景简介而不编造末条消息。
                Text(conversation.scenario)
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                    .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
                    .lineLimit(2)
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
                        .foregroundStyle(Tokens.Colors.textPrimary.opacity(0.3))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: conversation.id) {
                conversationRowContent(conversation)
            }
        }
    }

    /// 单条历史对话行：
    /// - 对话 Tab 下使用原生 `NavigationLink(value:)` 压入本页导航栈；
    /// - 练习中心复用外层导航栈时改用 `Button` 切换 `practiceID`，避免触发外层未注册 `String` 路由。
    private func conversationRow(_ conversation: ChatConversationSummary) -> some View {
        conversationRowLink(conversation)
            .listRowBackground(Tokens.Colors.card)
            .listRowSeparatorTint(Tokens.Colors.border)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // 不用 destructive role：SwiftUI 的自动消行动画会早于网络确认。
            // 只有模型收到 DELETE 成功后才移除行，失败时仍显示原会话。
            Button {
                Task { await model.deleteConversation(id: conversation.id) }
            } label: {
                Label(model.deletingIDs.contains(conversation.id) ? "正在删除…" : "删除",
                      systemImage: "trash")
            }
            .tint(Tokens.Colors.error)
            .disabled(model.deletingIDs.contains(conversation.id))
            .accessibilityIdentifier("chat.delete.\(conversation.id)")
        }
    }

    /// 居中空态/失败重试卡片，对应原型 `.empty` 的 60×60 图标块 + 标题 + 说明 + 按钮结构。
    private func emptyStateCard(icon: String, title: String, subtitle: String,
                                actionTitle: String, isDisabled: Bool,
                                action: @escaping () -> Void) -> some View {
        VStack(spacing: Tokens.Spacing.sm) {
            ChatIconTile(systemName: icon, size: 60, cornerRadius: 20, iconSize: 26)
            Text(title)
                .fontWeight(.bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
            Text(subtitle)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
                .multilineTextAlignment(.center)
            Button(actionTitle, action: action)
                .buttonStyle(.appSecondary)
                .disabled(isDisabled)
                .padding(.top, Tokens.Spacing.xxs)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Tokens.Spacing.xl)
    }

    private func openCreatedConversation() {
        guard let id = createdConversationId else { return }
        createdConversationId = nil
        // 等 sheet 完成退出再压入导航栈，避免两个系统转场同时争用展示状态。
        if fromPractice {
            practiceID = id
        } else if switchingScenarioID != nil {
            path = [id]
        } else {
            path.append(id)
        }
        switchingScenarioID = nil
        Task { await model.refreshConversations() }
    }
}

/// 两个入口共用相同能力提示，但不把“无法检查”误报成“AI 一定没有配置”。
struct ChatCapabilityNotice: View {
    let message: String
    let isChecking: Bool
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(message)
                .foregroundStyle(Tokens.Colors.textPrimary.opacity(ChatCompactLayout.secondaryTextOpacity))
            if isChecking {
                ProgressView()
            } else {
                Button("重新检查服务", action: retry)
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
    }
}

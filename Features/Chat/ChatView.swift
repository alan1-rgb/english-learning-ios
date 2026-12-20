import SwiftUI

/// 对话 Tab 的一级页面只管理列表与导航；创建成功后仍由详情 GET 读取正式历史。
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
        Group {
            if fromPractice {
                if let id = practiceID { conversation(id) }
                else { conversationList }
            } else {
                NavigationStack(path: $path) {
                    conversationList.navigationDestination(for: String.self) { id in conversation(id) }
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

    private func conversation(_ id: String) -> some View {
        ChatHistoryView(model: model.history(id: id), service: service, switchScenario: {
            switchingScenarioID = model.history(id: id).conversation?.scenarioId
            showsCreation = true
        }, newConversation: {
            switchingScenarioID = nil
            showsCreation = true
        }, showHistory: {
            if fromPractice { practiceID = nil } else { path = [] }
        })
        .id(id)
        .onAppear { model.didOpenConversation(id) }
    }

    private var conversationList: some View {
        List {
            // 固定放在首行，不受聊天列表为空、加载失败或 AI 未配置影响。
            // 复用当前 NavigationStack 打开已有任务页，返回后仍是原来的聊天列表。
            NavigationLink {
                SpeakingTasksView(service: speakingTasksService)
            } label: {
                Label("口语任务", systemImage: "mic.fill")
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .padding(.vertical, Tokens.Spacing.xs)
            }
            .listRowBackground(Tokens.Colors.card)
            .accessibilityIdentifier("chat.speakingTasks")

            if let message = model.capabilityMessage {
                ChatCapabilityNotice(message: message, isChecking: model.isCheckingCapabilities) {
                    Task { await model.refreshCapabilities() }
                }
                .listRowBackground(Tokens.Colors.card)
            }
            ForEach(model.conversations) { conversation in
                // 列表中的选择与新建使用同一条路径。练习中心不再嵌套第二个 NavigationStack。
                Button {
                    if fromPractice { practiceID = conversation.id } else { path.append(conversation.id) }
                } label: {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                        Text(conversation.title).fontWeight(.semibold)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                        Text(conversation.scenario).lineLimit(2)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                        Text("更新于 \(ChatTimestamp.text(conversation.updatedAt))")
                            .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                    }
                    .padding(.vertical, Tokens.Spacing.xs)
                }
                .listRowBackground(Tokens.Colors.card)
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
            if let message = model.errorMessage {
                VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                    Text(message)
                    Button("重试加载") { Task { await model.refreshConversations() } }
                        .disabled(model.isLoading)
                }
                .listRowBackground(Tokens.Colors.card)
            } else if !model.hasLoaded || model.isLoading {
                ProgressView("正在读取对话…")
                    .listRowBackground(Tokens.Colors.background)
            } else if model.conversations.isEmpty {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                    Text("暂无对话。")
                    Text("选择「新建对话」，从一个场景开始。")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                .listRowBackground(Tokens.Colors.background)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Tokens.Colors.background)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        .navigationTitle("AI 聊天")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { switchingScenarioID = nil; showsCreation = true } label: {
                    Label("新建对话", systemImage: "plus")
                }
                .disabled(!model.canOpenCreation)
                .accessibilityIdentifier("chat.create")
            }
        }
        .refreshable { await model.refresh() }
        // 与现有目录一致：首次读取独立完成，切 Tab 不会把正在检查的能力留在半途。
        .onAppear { Task { await model.refresh() } }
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
            Text(message).foregroundStyle(Tokens.Colors.textSecondary)
            if isChecking {
                ProgressView()
            } else {
                Button("重新检查服务", action: retry)
            }
        }
        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
    }
}

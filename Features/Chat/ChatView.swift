import SwiftUI

/// 对话 Tab 的一级页面只管理列表与导航；创建成功后仍由详情 GET 读取正式历史。
@MainActor
struct ChatView: View {
    @StateObject private var model: ChatListModel
    @State private var path: [String] = []
    @State private var showsCreation = false
    @State private var createdConversationId: String?
    private let service: ChatService

    init(service: ChatService) {
        self.service = service
        _model = StateObject(wrappedValue: ChatListModel(service: service))
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let message = model.capabilityMessage {
                    ChatCapabilityNotice(message: message, isChecking: model.isCheckingCapabilities) {
                        Task { await model.refreshCapabilities() }
                    }
                    .listRowBackground(Tokens.Colors.card)
                }
                ForEach(model.conversations) { conversation in
                    NavigationLink(value: conversation.id) {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(conversation.title).fontWeight(.semibold)
                                .foregroundStyle(Tokens.Colors.textPrimary)
                            Text(conversation.scenario).lineLimit(2)
                                .foregroundStyle(Tokens.Colors.textSecondary)
                            Text("更新于 \(ChatTimestamp.text(conversation.updatedAt))")
                                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                                .foregroundStyle(Tokens.Colors.textTertiary)
                        }
                        .padding(.vertical, Tokens.Spacing.xs)
                    }
                    .listRowBackground(Tokens.Colors.card)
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
                    Button { showsCreation = true } label: {
                        Label("新建对话", systemImage: "plus")
                    }
                    .disabled(!model.canOpenCreation)
                    .accessibilityIdentifier("chat.create")
                }
            }
            .navigationDestination(for: String.self) { id in
                // 列表保存每个会话模型，返回再进入时仍能重放尚未确认的原请求。
                ChatHistoryView(model: model.history(id: id), service: service)
            }
            .refreshable { await model.refresh() }
            // 与现有目录一致：首次读取独立完成，切 Tab 不会把正在检查的能力留在半途。
            .onAppear { Task { await model.refresh() } }
            .sheet(isPresented: $showsCreation, onDismiss: openCreatedConversation) {
                ChatCreationView(model: model) { detail in
                    createdConversationId = detail.id
                    showsCreation = false
                }
            }
        }
    }

    private func openCreatedConversation() {
        guard let id = createdConversationId else { return }
        createdConversationId = nil
        // 等 sheet 完成退出再压入导航栈，避免两个系统转场同时争用展示状态。
        path.append(id)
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

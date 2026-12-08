import SwiftUI

/// 这里只创建空会话。场景说明和目标来自接口，不在客户端复制另一份场景清单。
@MainActor
struct ChatCreationView: View {
    @ObservedObject var model: ChatListModel
    let created: (ChatConversationDetail) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let message = model.capabilityMessage {
                    ChatCapabilityNotice(message: message, isChecking: model.isCheckingCapabilities) {
                        Task { await model.refreshCapabilities() }
                    }
                    .listRowBackground(Tokens.Colors.card)
                }
                Section("选择对话场景") {
                    ForEach(model.scenarios) { scenario in
                        Button { model.selectScenario(scenario.id) } label: {
                            HStack(alignment: .top, spacing: Tokens.Spacing.sm) {
                                VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                                    Text(scenario.title).fontWeight(.semibold)
                                        .foregroundStyle(Tokens.Colors.textPrimary)
                                    Text(scenario.scenario).foregroundStyle(Tokens.Colors.textSecondary)
                                    Text("目标：\(scenario.goal)")
                                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                                        .foregroundStyle(Tokens.Colors.textSecondary)
                                }
                                Spacer(minLength: 0)
                                if model.selectedScenarioId == scenario.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Tokens.Colors.primary)
                                }
                            }
                            .padding(.vertical, Tokens.Spacing.xs)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isCreating || model.isLoadingScenarios)
                        .accessibilityAddTraits(model.selectedScenarioId == scenario.id ? .isSelected : [])
                        .listRowBackground(Tokens.Colors.card)
                    }
                    if let message = model.scenarioMessage {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(message)
                            Button("重试加载场景") { Task { await model.refreshScenarios() } }
                                .disabled(model.isLoadingScenarios || model.isCreating)
                        }
                    } else if !model.hasLoadedScenarios || model.isLoadingScenarios {
                        ProgressView("正在读取场景…")
                    } else if model.scenarios.isEmpty {
                        Text("暂无可用场景，请稍后重试。")
                            .foregroundStyle(Tokens.Colors.textSecondary)
                        Button("重新加载场景") { Task { await model.refreshScenarios() } }
                    }
                }
                if let message = model.creationMessage {
                    Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                        .listRowBackground(Tokens.Colors.card)
                }
                Button {
                    Task {
                        if let detail = await model.createSelectedConversation() { created(detail) }
                    }
                } label: {
                    HStack {
                        if model.isCreating { ProgressView() }
                        Text(model.isCreating ? "正在创建…" : "创建并进入对话")
                    }
                    .frame(maxWidth: .infinity)
                }
                // 48pt 最小高度和加载指示器颜色由按钮样式提供，不再叠加旧的 44pt 内容高度。
                .buttonStyle(.appPrimary)
                .disabled(!model.canCreate)
                .accessibilityIdentifier("chat.confirmCreation")
                .listRowBackground(Tokens.Colors.card)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Tokens.Colors.background)
            .tint(Tokens.Colors.primary)
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .navigationTitle("新建对话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(model.isCreating)
                }
            }
        }
        // POST 可能已在服务器创建会话，期间禁止滑动关闭；失败后可以关闭并保留重试键。
        .interactiveDismissDisabled(model.isCreating)
        .onAppear { Task { await model.prepareCreation() } }
    }
}

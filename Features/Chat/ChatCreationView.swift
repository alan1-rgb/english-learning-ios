import SwiftUI

/// 这里只创建空会话。场景说明和目标来自接口，不在客户端复制另一份场景清单。
@MainActor
struct ChatCreationView: View {
    @ObservedObject var model: ChatListModel
    // 详情页传入当前场景时，点选其他场景即创建新会话；新建入口仍保留原确认按钮。
    var currentScenarioID: String? = nil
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
                if currentScenarioID != nil {
                    Text("选择新场景会开启新对话，原对话仍保留在列表中。")
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .listRowBackground(Tokens.Colors.card)
                }
                Section("选择对话场景") {
                    ForEach(model.scenarios) { scenario in
                        Button {
                            if currentScenarioID != nil {
                                Task {
                                    // 在同一次主线程任务内选中并发起创建，快速连点不能改写前一点击的场景。
                                    guard !model.isCreating else { return }
                                    model.selectScenario(scenario.id)
                                    if let detail = await model.createSelectedConversation() { created(detail) }
                                }
                            } else {
                                model.selectScenario(scenario.id)
                            }
                        } label: {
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
                                if (currentScenarioID ?? model.selectedScenarioId) == scenario.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(Tokens.Colors.primary)
                                }
                            }
                            .padding(.vertical, Tokens.Spacing.xs)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isCreating || model.isLoadingScenarios
                                  || (currentScenarioID != nil && (!model.canCreate || scenario.id == currentScenarioID)))
                        .accessibilityAddTraits((currentScenarioID ?? model.selectedScenarioId) == scenario.id ? .isSelected : [])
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
                if currentScenarioID == nil {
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
                    // 新建入口保留明确确认；场景切换则在点选场景后直接走同一个创建接口。
                    .buttonStyle(.appPrimary)
                    .disabled(!model.canCreate)
                    .accessibilityIdentifier("chat.confirmCreation")
                    .listRowBackground(Tokens.Colors.card)
                } else if model.isCreating {
                    ProgressView("正在开启新场景…")
                        .listRowBackground(Tokens.Colors.card)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Tokens.Colors.background)
            .tint(Tokens.Colors.primary)
            .designFont(Tokens.Typography.bodySize, relativeTo: .body)
            .navigationTitle(currentScenarioID == nil ? "新建对话" : "切换场景")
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

import SwiftUI

/// 选择对话场景底部弹层（对应原型 `chooseScene()`）。
/// 这里只创建空会话；场景说明和目标来自接口，不在客户端复制另一份场景清单。
@MainActor
struct ChatCreationView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: ChatListModel
    // 详情页传入当前场景时，点选其他场景即创建新会话；新建入口仍保留原确认按钮。
    var currentScenarioID: String? = nil
    let created: (ChatConversationDetail) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            List {
                if let message = model.capabilityMessage {
                    Section {
                        ChatCapabilityNotice(message: message, isChecking: model.isCheckingCapabilities) {
                            Task { await model.refreshCapabilities() }
                        }
                        .listRowBackground(palette.card.color)
                    }
                }
                if currentScenarioID != nil {
                    Section {
                        Text("选择新场景会开启新对话，原对话仍保留在列表中。")
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
                            .listRowBackground(palette.card.color)
                    }
                }
                Section {
                    ForEach(model.scenarios) { scenario in
                        scenarioRow(scenario)
                    }
                    if let message = model.scenarioMessage {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text(message)
                                .foregroundStyle(palette.textPrimary.color)
                            Button("重试加载场景") { Task { await model.refreshScenarios() } }
                                .disabled(model.isLoadingScenarios || model.isCreating)
                        }
                        .listRowBackground(palette.card.color)
                    } else if !model.hasLoadedScenarios || model.isLoadingScenarios {
                        HStack {
                            Spacer()
                            ProgressView("正在读取场景…")
                            Spacer()
                        }
                        .listRowBackground(palette.card.color)
                    } else if model.scenarios.isEmpty {
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            Text("暂无可用场景，请稍后重试。")
                                .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
                            Button("重新加载场景") { Task { await model.refreshScenarios() } }
                        }
                        .listRowBackground(palette.card.color)
                    }
                }
                if let message = model.creationMessage {
                    Section {
                        Text(message)
                            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                            .foregroundStyle(palette.error.color)
                            .listRowBackground(palette.card.color)
                    }
                }
                if currentScenarioID == nil {
                    Section {
                        Button {
                            Task {
                                if let detail = await model.createSelectedConversation() { created(detail) }
                            }
                        } label: {
                            HStack(spacing: Tokens.Spacing.xs) {
                                if model.isCreating { ProgressView() }
                                Text(model.isCreating ? "正在创建…" : "创建并进入对话")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        // 新建入口保留明确确认；场景切换则在点选场景后直接走同一个创建接口。
                        .buttonStyle(.appPrimary)
                        .disabled(!model.canCreate)
                        .accessibilityIdentifier("chat.confirmCreation")
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                } else if model.isCreating {
                    Section {
                        HStack {
                            Spacer()
                            ProgressView("正在开启新场景…")
                            Spacer()
                        }
                        .listRowBackground(palette.card.color)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .appPageCanvas(grouped: true)
        .tint(palette.accentText.color)
        .designFont(Tokens.Typography.bodySize, relativeTo: .body)
        // 对齐原型底部抽屉高度与顶部拖动手柄，兼顾小屏浏览与长场景清单展开。
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // POST 可能已在服务器创建会话，期间禁止滑动关闭；失败后可以关闭并保留重试键。
        .interactiveDismissDisabled(model.isCreating)
        .onAppear { Task { await model.prepareCreation() } }
    }

    /// 底部抽屉标题栏：标题统一为「选择对话场景」，右侧保留 44×44 关闭按钮。
    private var sheetHeader: some View {
        HStack(alignment: .center) {
            Text("选择对话场景")
                .designFont(18, relativeTo: .headline, weight: .bold)
                .foregroundStyle(palette.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isCreating)
            .accessibilityLabel("关闭")
        }
        .padding(.top, 14)
        .padding(.bottom, 4)
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .background(palette.background.color)
    }

    /// 单个场景行：40×40 圆角图标块 + 场景名/说明/目标 + 选中对勾或切换箭头，最小高度 53pt。
    private func scenarioRow(_ scenario: ChatScenario) -> some View {
        let isSelected = (currentScenarioID ?? model.selectedScenarioId) == scenario.id
        return Button {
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
            HStack(alignment: .center, spacing: Tokens.Spacing.sm) {
                ChatIconTile(systemName: "bubble.left.and.bubble.right")
                VStack(alignment: .leading, spacing: 3) {
                    Text(scenario.title)
                        .fontWeight(.bold)
                        .foregroundStyle(palette.textPrimary.color)
                    Text(scenario.scenario)
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
                    Text("目标：\(scenario.goal)")
                        .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                        .foregroundStyle(palette.textPrimary.color.opacity(ChatCompactLayout.secondaryTextOpacity))
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(palette.accentText.color)
                } else if currentScenarioID != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textPrimary.color.opacity(0.45))
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 53, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isCreating || model.isLoadingScenarios
                  || (currentScenarioID != nil && (!model.canCreate || scenario.id == currentScenarioID)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .listRowBackground(palette.card.color)
        .listRowSeparatorTint(palette.border.color)
    }
}

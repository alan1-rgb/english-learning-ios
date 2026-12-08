import SwiftUI

/// 今日摘要从服务端读取；开始学习切换到已有学习 Tab，避免创建两套互不知情的学习队列。
@MainActor
struct HomeView: View {
    @ObservedObject var model: TodayModel
    let startStudy: (StudyModel.Scope) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.xl) {
                    if let queue = model.queue {
                        if !queue.schedulingEnabled {
                            Text("自动调度尚未开启，暂时无法评级。可先选词书、查词或查看计划。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        }
                        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                            Text("今日新词")
                                .designFont(Tokens.Typography.headingSize, relativeTo: .title3, weight: .semibold)
                            Text("\(queue.newWordsUsed) / \(queue.dailyNewLimit)")
                                .designFont(Tokens.Typography.titleSize, relativeTo: .largeTitle, weight: .bold)
                                .monospacedDigit()
                            // 额度可能为 0；进度条用至少 1 作分母，文字仍忠实显示服务器额度。
                            ProgressView(value: Double(min(queue.newWordsUsed, queue.dailyNewLimit)),
                                         total: Double(max(1, queue.dailyNewLimit)))
                                .accessibilityLabel("今日新词进度")
                                .accessibilityValue("\(queue.newWordsUsed) / \(queue.dailyNewLimit)")
                            Text("\(queue.localDate) · \(queue.timezone)")
                            Text("首次有效学习才计入进度，浏览与收藏不消耗额度。")
                                .foregroundStyle(Tokens.Colors.textSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // 摘要卡交由共用容器提供 16pt 留白和灰色表面，数据与进度计算保持原样。
                        .speakerCard()
                        HStack {
                            Label("到期复习", systemImage: "clock")
                            Spacer()
                            Text(model.dueCountText).monospacedDigit().fontWeight(.semibold)
                        }
                        // 对齐 Web：关闭调度仍允许进入学习查看词条，评级由学习页单独限制。
                        // 同一组入口分别使用实心主按钮与描边次按钮，点击仍进入原来的学习范围。
                        Button("开始闪卡学习 →") { startStudy(.all) }
                            .buttonStyle(.appPrimary)
                            .accessibilityIdentifier("home.startStudy")
                        Button("到期复习") { startStudy(.due) }
                            .buttonStyle(.appSecondary)
                        Text("到期学习 / 重学 → 到期复习 → 新词。最多展示当前 100 项，完成后重新读取后续队列。")
                            .foregroundStyle(Tokens.Colors.textSecondary)
                        if queue.items.isEmpty {
                            Text("当前没有待学词。可以选择词书，或稍后回来复习。")
                        }
                    }
                    if model.isLoading && model.queue == nil {
                        ProgressView("正在读取今日计划…")
                    }
                    if let message = model.errorMessage {
                        Text(message).accessibilityIdentifier("home.error")
                    }
                    Button("刷新队列") { Task { await model.refresh() } }
                        .buttonStyle(.appSecondary)
                        .disabled(model.isLoading)
                }
                .designFont(Tokens.Typography.bodySize, relativeTo: .body)
                .padding(Tokens.Spacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Tokens.Colors.background)
            .navigationTitle("今日")
            .refreshable { await model.refresh() }
            .task { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        // 沿用首页注入的网络配置，设置页只负责自己的账号快照与保存状态。
                        SettingsView(service: model.settingsService)
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("home.settings")
                }
            }
        }
    }
}

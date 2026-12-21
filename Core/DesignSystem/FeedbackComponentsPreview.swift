#if DEBUG
import SwiftUI

/// macOS/Xcode 的复测入口：不需要登录、不访问网络，便于核对浅深色、长文与减弱动态效果。
/// 这里只演示公共组件；聊天的真实发送、图片、音频和重试仍需在对应业务页面验收。
private struct FeedbackComponentsPreview: View {
    @State private var enabled = true
    @State private var showsTag = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                Text("进度与加载")
                ProgressView("尚未开始", value: 0)
                ProgressView("正在上传", value: 0.5)
                ProgressView("已完成", value: 1)
                ProgressView("正在读取较长的内容，请稍候…")
                ChatWaitingView()
                ProgressView("主色背景上的加载")
                    .progressViewStyle(AppProgressViewStyle(tint: Tokens.Colors.onPrimary))
                    .foregroundStyle(Tokens.Colors.onPrimary)
                    .padding(Tokens.Spacing.md)
                    .background(Tokens.Colors.primary, in: RoundedRectangle(cornerRadius: Tokens.Radius.bubble))

                Toggle("朗读前瞻一组", isOn: $enabled)
                Toggle("禁用的开关（当前开启）", isOn: .constant(true)).disabled(true)
                Toggle("禁用的开关（当前关闭）", isOn: .constant(false)).disabled(true)
                Toggle("这是一段足够长的开关说明，用于检查大字体时换行与滑块之间的间距", isOn: $enabled)
                AppTag(title: "AI", systemImage: "sparkles", appearance: .filled)
                if showsTag {
                    AppTag(title: "很长的单词标签 cet4-extended-vocabulary-filter") { showsTag = false }
                } else {
                    Button("恢复标签") { showsTag = true }
                }
                AppTag(title: "不可清除的筛选", remove: {}).disabled(true)
            }
            .padding(Tokens.Spacing.md)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .progressViewStyle(AppProgressViewStyle())
        .toggleStyle(AppToggleStyle())
    }
}

struct FeedbackComponentsPreview_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            FeedbackComponentsPreview()
                .preferredColorScheme(.light)
                .previewDisplayName("浅色 · 默认字号")
            FeedbackComponentsPreview()
                .preferredColorScheme(.dark)
                .previewDisplayName("深色 · 默认字号")
            FeedbackComponentsPreview()
                .preferredColorScheme(.dark)
                .environment(\.dynamicTypeSize, .accessibility3)
                // accessibilityReduceMotion 是系统提供的只读环境值，不能用 environment 写入。
                // 需要验证减弱动态效果时，在 Simulator 的“设置 → 辅助功能 → 动态效果”中开启。
                .previewDisplayName("深色 · 大字体")
            AppStateSamplesPreview()
                .preferredColorScheme(.light)
                .previewDisplayName("通用四态 · 浅色")
            AppStateSamplesPreview()
                .preferredColorScheme(.dark)
                .previewDisplayName("通用四态 · 深色")
            AppStateSamplesPreview()
                .preferredColorScheme(.light)
                .environment(\.dynamicTypeSize, .accessibility3)
                .previewDisplayName("通用四态 · 辅助大字号")
        }
    }
}

/// 仅在 #if DEBUG 预览中复刻原型 `states` 页四态切换（加载中 / 空状态 / 失败 / 重试成功），
/// 不进入生产导航，也不产生任何网络请求，便于在 Xcode 预览中核对视觉与 Dynamic Type 适配。
private struct AppStateSamplesPreview: View {
    private enum DemoState: String, CaseIterable, Identifiable {
        case loading = "加载中"
        case empty = "空状态"
        case error = "失败"
        case success = "成功"

        var id: String { rawValue }
    }

    @State private var current: DemoState = .loading
    @State private var retryTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    Picker("页面状态", selection: $current) {
                        ForEach(DemoState.allCases) { state in
                            Text(state.rawValue).tag(state)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch current {
                    case .loading:
                        AppStateView.loading(message: "正在加载课程…")
                    case .empty:
                        AppStateView.empty(
                            symbol: "bookmark",
                            title: "这里还没有内容",
                            message: "开始阅读或查词后，你的记录会显示在这里。",
                            actionTitle: "去看看"
                        ) {}
                    case .error:
                        AppStateView.error(
                            title: "暂时无法加载",
                            message: "网络连接中断，你的学习进度已保留。",
                            actionTitle: "重试"
                        ) {
                            retryToSuccess()
                        }
                    case .success:
                        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                            Label("已重新连接并加载完成", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(Tokens.Colors.success)
                                .fontWeight(.semibold)
                            Text("列表数据已恢复展示。")
                                .foregroundStyle(Tokens.Colors.textTertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .speakerCard()
                    }
                }
                .padding(Tokens.Spacing.md)
            }
            .background(Tokens.Colors.background)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .tint(Tokens.Colors.primary)
            .navigationTitle("页面状态预览")
            .navigationBarTitleDisplayMode(.inline)
            .onDisappear { retryTask?.cancel() }
        }
    }

    /// 模拟原型失败态点击「重试」后进入加载中 750ms 再切至成功态的完整节奏。
    private func retryToSuccess() {
        retryTask?.cancel()
        current = .loading
        retryTask = Task {
            do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
            current = .success
        }
    }
}
#endif

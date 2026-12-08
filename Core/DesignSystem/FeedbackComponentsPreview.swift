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
                // accessibilityReduceMotion 是系统提供的只读环境值，不能通过 environment 写入。
                // 请在 Simulator 的辅助功能设置开启“减弱动态效果”后复测；强行赋值会阻断 Debug/XCTest 编译。
                .previewDisplayName("深色 · 大字体 · 减弱动态效果随系统")
        }
    }
}
#endif

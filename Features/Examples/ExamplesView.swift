import SwiftUI

/// 能力提示放在页面级，课文即使有很多句，也只出现一处查询状态和重试按钮。
@MainActor
struct ExamplesCapabilityView: View {
    @ObservedObject var model: ExamplesModel

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            if model.isChecking { ProgressView("正在检查 AI 例句服务…") }
            if let notice = model.capabilityNotice {
                Text(verbatim: notice).foregroundStyle(Tokens.Colors.textSecondary)
                Button("重试 AI 例句服务") { Task { await model.refreshCapability() } }
                    .disabled(model.isChecking)
            }
        }
        .buttonStyle(.borderless)
    }
}

/// 单词和课文句共用同一个入口，来源构造由父页面负责，生成仍需用户明确点击。
@MainActor
struct ExamplesEntryView: View {
    @ObservedObject var model: ExamplesModel
    let target: ExamplesTarget
    let onWillOpen: () -> Void
    let onWillRead: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Button {
                if model.target == target { model.close() }
                else {
                    onWillOpen()
                    model.open(target)
                }
            } label: {
                Label(model.target == target ? "收起 AI 例句" : "AI 例句", systemImage: "sparkles")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(!model.canOpen || target.validationMessage != nil)
            if let message = target.validationMessage {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
            }
            if model.target == target {
                ExamplesResultView(model: model, reading: model.reading, onWillRead: onWillRead)
            }
        }
        // List 内有多个按钮时，默认行点击样式可能一起触发；显式样式让操作各自独立。
        .buttonStyle(.borderless)
    }
}

@MainActor
private struct ExamplesResultView: View {
    @ObservedObject var model: ExamplesModel
    @ObservedObject var reading: TTSReadingModel
    let onWillRead: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text("点击获取后，所选单词或本句原文会发送给部署者配置的 AI 服务。结果仅供学习参考，成功后保存到你的私人缓存。")
                .font(.footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)
            Button(model.generateTitle) { Task { await model.generate() } }
                .disabled(!model.canGenerate)
                .accessibilityIdentifier("examples.generate")
            if model.isGenerating { ProgressView("正在读取例句…") }
            if let message = model.generationError {
                Text(verbatim: message).accessibilityIdentifier("examples.error")
            }
            if let response = model.response {
                // status 和 message 都来自本次响应；业务 busy/unavailable 不是成功，也不是空列表。
                Text("状态：\(response.status)").font(.caption)
                Text(verbatim: response.message).textSelection(.enabled)
                if let notice = response.cacheNotice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .accessibilityIdentifier("examples.cached")
                }
                if response.status == "ready" {
                    if response.examples.isEmpty { Text("暂无例句，可再次获取。") }
                    ForEach(Array(response.examples.enumerated()), id: \.offset) { index, example in
                        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
                            // 纯文本渲染，不把模型返回内容当作 Markdown 链接或 HTML 执行。
                            Text(verbatim: example.text).textSelection(.enabled)
                            Text(verbatim: example.translation)
                                .foregroundStyle(Tokens.Colors.textSecondary)
                                .textSelection(.enabled)
                            Button {
                                onWillRead()
                                model.readExample(at: index)
                            } label: {
                                Label("朗读例句 \(index + 1)", systemImage: "speaker.wave.2")
                            }
                            .disabled(!reading.configured || example.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("examples.read.\(index)")
                        }
                    }
                }
            }
            if reading.isChecking { ProgressView("检查朗读服务…") }
            if reading.isReading { Button("停止例句朗读") { reading.stop() } }
            if let notice = reading.notice {
                Text(notice).font(.footnote).foregroundStyle(Tokens.Colors.textSecondary)
                Button("重试例句朗读服务") { Task { await reading.refreshCapability() } }
                    .disabled(reading.isChecking)
            }
        }
        .task { await reading.refreshCapability() }
    }
}

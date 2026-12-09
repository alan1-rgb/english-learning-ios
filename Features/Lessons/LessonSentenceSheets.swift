import SwiftUI

/// sheet 挂在整个句子列表上，并直接观察两个子模型；单句滚出屏幕不会销毁弹层。
/// 关闭只清理弹层自己的请求和朗读，不调用课文的 suspend、选句或滚动方法。
@MainActor
struct LessonSentenceSheets: ViewModifier {
    @ObservedObject var examples: ExamplesModel
    @ObservedObject var explanation: LessonExplanationModel
    let onWillRead: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(
                get: { examples.target != nil },
                set: { if !$0 { examples.close() } }
            )) {
                LessonExamplesSheet(model: examples, onWillRead: onWillRead)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: Binding(
                get: { explanation.target != nil },
                set: { if !$0 { explanation.close() } }
            )) {
                LessonExplanationView(model: explanation)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
    }
}

/// 课文例句只在用户点 Tab 后出现；出现即请求，成功时只展示英文、译文和逐条朗读。
/// 单词详情仍使用原来的 ExamplesEntryView，这里不改变其他页面的获取流程。
@MainActor
struct LessonExamplesSheet: View {
    @ObservedObject var model: ExamplesModel
    let onWillRead: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.lg) {
                    if model.isGenerating || (model.response == nil && model.generationError == nil) {
                        ProgressView("正在加载例句…")
                            .accessibilityIdentifier("lesson.examples.loading")
                    } else if let message = failureMessage {
                        Text(verbatim: message)
                            .accessibilityIdentifier("examples.error")
                        Button("重试") { Task { await model.generate() } }
                            .buttonStyle(.appSecondary)
                            .accessibilityIdentifier("lesson.examples.retry")
                    } else if let response = model.response {
                        // 数组索引区分内容恰好相同的两条例句，保留服务端给定的顺序。
                        ForEach(Array(response.examples.enumerated()), id: \.offset) { index, example in
                            LessonExampleRow(model: model, reading: model.reading,
                                             example: example, index: index, onWillRead: onWillRead)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Tokens.Spacing.lg)
            }
            .navigationTitle("例句")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { model.close() }
                        .accessibilityIdentifier("lesson.examples.close")
                }
            }
            .background(Tokens.Colors.background)
        }
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        // task 随 sheet 消失自动取消；模型继续负责取消真正的网络请求和拦截迟到响应。
        .task(id: model.target) {
            if let target = model.target { await model.generateIfNeeded(for: target) }
        }
        .task { await model.reading.refreshCapability() }
        .accessibilityIdentifier("lesson.examples.panel")
    }

    private var failureMessage: String? {
        if let message = model.generationError { return message }
        guard let response = model.response else { return nil }
        // busy、不可用及空结果都需要可见的重试入口，但不向用户展示内部状态码。
        if response.status != "ready" {
            return response.message.isEmpty ? "暂时无法获取例句，请重试。" : response.message
        }
        return response.examples.isEmpty ? "暂无例句，请重试。" : nil
    }
}

/// 每行直接观察朗读模型，按钮才会随播放开始、停止和能力检查即时刷新。
@MainActor
private struct LessonExampleRow: View {
    @ObservedObject var model: ExamplesModel
    @ObservedObject var reading: TTSReadingModel
    let example: AIExample
    let index: Int
    let onWillRead: () -> Void

    private var isReading: Bool { reading.isReading && reading.currentSentenceIndex == index }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            // 使用纯文本避免将服务返回的内容解释成 Markdown 链接。
            Text(verbatim: example.text).textSelection(.enabled)
            Text(verbatim: example.translation)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .textSelection(.enabled)
            Button {
                if isReading { reading.stop() }
                else {
                    onWillRead()
                    model.readExample(at: index)
                }
            } label: {
                Label(isReading ? "停止朗读" : "朗读例句 \(index + 1)",
                      systemImage: isReading ? "stop.fill" : "speaker.wave.2")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(!reading.configured || example.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("examples.read.\(index)")
            // 只有朗读失败时补上错误与恢复入口；成功态不增加服务说明或额外操作。
            if let notice = reading.notice, !reading.isChecking {
                Text(verbatim: notice).font(.footnote)
                Button("重试朗读") { Task { await reading.refreshCapability() } }
            }
        }
    }
}

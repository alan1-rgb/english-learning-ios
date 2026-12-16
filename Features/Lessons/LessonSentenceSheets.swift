import SwiftUI

/// 四个标签共用外层面板。只使用点击星标时的目标句，正文的播放进度可以与练习不同。
@MainActor
struct LessonPracticeContent: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var panels: LessonReaderPanels
    let lesson: LessonDetail
    let index: Int
    let service: LessonsService
    let language: LessonReadingLanguage
    let dictate: () -> Void

    var body: some View {
        let sentence = lesson.sentences[index]
        VStack(alignment: .leading, spacing: 0) {
            LessonQuote(english: sentence.text, translation: sentence.translation, language: language)
                .accessibilityIdentifier("lesson.practice.sentence")
            LessonSentenceActionTabs(selectedTab: panels.actions.selectedTab, sentenceIndex: index) {
                panels.select($0, model: model)
            }
            switch panels.actions.selectedTab {
            case .examples:
                LessonExamplesContent(model: model.examples,
                                      target: .sentence(lessonId: lesson.id, contentVersion: lesson.version,
                                                        sentenceIndex: index),
                                      language: language, onWillRead: { model.suspend() })
            case .dictation:
                Text("听原句后写出英文，进入听写页后会隐藏原文。")
                    .font(.footnote).padding(.bottom, 14)
                Button("开始本句听写", action: dictate)
                    .buttonStyle(.appPrimary)
                    .disabled(!model.isActive || !(1...100).contains(lesson.version) || index >= 200)
                    .accessibilityIdentifier("lesson.dictation.confirm")
            case .speaking:
                LessonSpeakingView(model: model.speaking, lesson: lesson, service: service) {
                    panels.close(model: model)
                }
                .onChange(of: model.speaking.target) { target in
                    // 跟读的“下一句”只切换练习目标，标题和引用也要随它更新。
                    if let target = target { panels.followSpeaking(target, lesson: lesson) }
                }
            case .explanation:
                LessonExplanationView(model: model.explanation)
            }
        }
    }
}

/// 练习与查词共用同一种引用排版。仅译文时缺失内容给出提示，不偷偷回显英文。
struct LessonQuote: View {
    let english: String
    let translation: String
    let language: LessonReadingLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if language != .translation { Text(verbatim: english).textSelection(.enabled) }
            if language != .english, !translation.isEmpty || language == .translation {
                Text(verbatim: translation.isEmpty ? "暂无译文" : translation)
                    .font(.footnote).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14).background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: 15))
    }
}

/// 直接观察例句模型，能力检查完成后再打开目标。重绘不会重复调用 open 清掉在途请求。
@MainActor
struct LessonExamplesContent: View {
    @ObservedObject var model: ExamplesModel
    let target: ExamplesTarget
    let language: LessonReadingLanguage
    let onWillRead: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let message = target.validationMessage {
                Text(message).foregroundStyle(Tokens.Colors.error)
            } else if !model.canOpen {
                ExamplesCapabilityView(model: model)
            } else {
                results.task(id: target) {
                    // 切标签会移除这棵子树，同时关闭模型，旧任务不能重新打开上一句。
                    guard !Task.isCancelled else { return }
                    if model.target != target { model.open(target) }
                    // open 会清理旧的朗读能力，必须等它完成再查询，避免刚查到的能力被重置。
                    async let capability: Void = model.reading.refreshCapability()
                    await model.generateIfNeeded(for: target)
                    await capability
                }
            }
        }
        .accessibilityIdentifier("lesson.examples.panel")
    }

    @ViewBuilder private var results: some View {
        if model.target != target || model.isGenerating || (model.response == nil && model.generationError == nil) {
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
                                 example: example, index: index, language: language, onWillRead: onWillRead)
            }
        }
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
    let language: LessonReadingLanguage
    let onWillRead: () -> Void

    private var isReading: Bool { reading.isReading && reading.currentSentenceIndex == index }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Button {
                if isReading { reading.stop() }
                else {
                    onWillRead()
                    model.readExample(at: index)
                }
            } label: {
                Label(isReading ? "停止朗读" : "朗读例句",
                      systemImage: isReading ? "stop.fill" : "speaker.wave.2")
                    .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            }
            .disabled(!reading.configured || example.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("examples.read.\(index)")
            // 不在每条例句下重复服务状态说明；不可用原因保留为辅助功能提示。
            // 播放失败时原按钮仍可再次朗读，能力检查失败则在重新打开 sheet 时重新查询。
            .accessibilityHint(reading.notice ?? "")
            LessonQuote(english: example.text, translation: example.translation, language: language)
        }
    }
}

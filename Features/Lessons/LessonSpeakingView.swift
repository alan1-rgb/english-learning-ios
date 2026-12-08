import SwiftUI
import UIKit

/// 课文统一持有录音模型，半屏只组织步骤；关闭视图不会销毁已完成结果或待上传草稿。
/// 原句播放器归半屏独立持有，播放与切句都不会触发正文的高亮、进度或自动滚动。
@MainActor
struct LessonSpeakingView: View {
    @ObservedObject var model: LessonSpeakingModel
    @StateObject private var reference: LessonSpeakingReferenceModel
    let lesson: LessonDetail
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var detent: PresentationDetent = .medium
    @State private var showsDetails = false

    init(model: LessonSpeakingModel, lesson: LessonDetail, service: LessonsService) {
        self.model = model
        self.lesson = lesson
        _reference = StateObject(wrappedValue: LessonSpeakingReferenceModel(lesson: lesson, service: service))
    }

    private var targets: [SpeakingTarget] {
        lesson.sentences.enumerated().map {
            SpeakingTarget(contentVersion: lesson.version, sentenceIndex: $0.offset, text: $0.element.text)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            HStack {
                Text("逐句跟读").fontWeight(.semibold)
                if let target = model.target {
                    Text("第 \(target.sentenceIndex + 1) / \(lesson.sentences.count) 句")
                        .foregroundStyle(Tokens.Colors.textSecondary)
                }
                Spacer()
                Button("关闭") {
                    reference.stop()
                    model.close()
                }
                .accessibilityIdentifier("lesson.speaking.close")
            }
            stepIndicator
            // medium 是首次打开的高度；内容过长可以内部滚动或上拉到 large，避免小屏与大字被裁掉。
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                    if let target = model.target {
                        stepContent(target: target)
                    }
                    if let message = model.message {
                        Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                            .accessibilityIdentifier("lesson.speaking.message")
                    }
                    if let message = reference.message {
                        Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Tokens.Spacing.xs)
            }
            // 默认只有一行；说明和历史共用折叠入口，不和当前步骤争夺半屏空间。
            DisclosureGroup(isExpanded: $showsDetails) {
                ScrollView {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
                        Text(LessonSpeakingModel.comparisonNotice)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                        if let target = model.target { historySection(target: target) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            } label: {
                Text("说明与本句历史记录")
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
            }
            .accessibilityIdentifier("lesson.speaking.details")
        }
        .padding(Tokens.Spacing.md)
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onAppear {
            // 历史属于整课，切句不取消正在执行的读取；模型会过滤出本句的记录。
            Task { await model.refreshHistory() }
        }
        .onChange(of: model.target) { _ in
            reference.stop()
            showsDetails = false
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { reference.stop() }
        }
        .onDisappear {
            // 覆盖下滑、关闭按钮和父页面离开三种路径；close 可重复调用，先停录再封存草稿。
            reference.deactivate()
            model.close()
        }
        .accessibilityIdentifier("lesson.speaking.panel")
    }

    private var stepIndicator: some View {
        HStack(spacing: Tokens.Spacing.sm) {
            ForEach(SpeakingStep.allCases, id: \.rawValue) { step in
                Text("\(step.rawValue) \(step.title)")
                    .fontWeight(model.step == step ? .semibold : .regular)
                    .foregroundStyle(model.step == step ? Tokens.Colors.primary : Tokens.Colors.textSecondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(model.step == step ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(model.step.rawValue) 步，共 3 步：\(model.step.title)")
        .accessibilityIdentifier("lesson.speaking.step")
    }

    @ViewBuilder
    private func stepContent(target: SpeakingTarget) -> some View {
        switch model.step {
        case .listen:
            Text(target.text).textSelection(.enabled)
            referenceButton(target: target)
            Button("开始练习") {
                reference.stop()
                model.prepareRecording()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("lesson.speaking.begin")
        case .record:
            recorderControls
        case .compare:
            if let recording = model.result {
                RecordingComparisonView(recording: recording)
            }
            HStack {
                Button {
                    reference.stop()
                    model.togglePlayback()
                } label: {
                    Label(model.isPlaying ? "停止回放" : "回放我的", systemImage: model.isPlaying ? "stop.fill" : "play.fill")
                }
                .disabled(model.fileURL == nil || model.isRequestingPermission)
                .accessibilityIdentifier("lesson.speaking.playback")
                referenceButton(target: target)
            }
            HStack {
                Button("再录一次") {
                    reference.stop()
                    model.stopPlayback()
                    model.prepareRecording()
                }
                Spacer()
                if model.nextTarget(in: targets) != nil {
                    Button("下一句") {
                        reference.stop()
                        model.selectNext(in: targets)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("lesson.speaking.next")
                } else {
                    Button("完成练习") {
                        reference.stop()
                        model.close()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("lesson.speaking.finish")
                }
            }
        }
    }

    private func referenceButton(target: SpeakingTarget) -> some View {
        Button {
            model.stopPlayback()
            Task { await reference.play(target) }
        } label: {
            Label(reference.isLoading ? "正在准备原句…" : "听原句", systemImage: "speaker.wave.2")
        }
        .disabled(reference.isLoading)
        .accessibilityIdentifier("lesson.speaking.reference")
    }

    private var recorderControls: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            Text(LessonTimeline.timeText(milliseconds: model.durationMs))
                .monospacedDigit()
                .designFont(Tokens.Typography.titleSize, relativeTo: .title)
                .accessibilityLabel("录音时长 \(model.durationMs / 1_000) 秒")
            Button {
                reference.stop()
                if model.phase == .recording {
                    Task { await model.finishRecording() }
                } else {
                    Task { await model.startRecording() }
                }
            } label: {
                Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill")
                    .font(.largeTitle)
                    .frame(width: 80, height: 80)
                    .foregroundStyle(Tokens.Colors.onPrimary)
                    .background(Tokens.Colors.primary, in: Circle())
            }
            .disabled(model.phase != .recording && !model.canRecord)
            .accessibilityLabel(model.phase == .recording ? "停止录音并转写" : (model.fileURL == nil ? "开始录音" : "重新录音"))
            .accessibilityHint("停录后自动上传转写；下滑关闭则保留本句草稿")
            .accessibilityIdentifier("lesson.speaking.record")
            Text("最长 \(model.maximumDurationMs / 1_000) 秒 · 停录后自动转写")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(Tokens.Colors.textSecondary)
            if model.isRequestingPermission { ProgressView("等待麦克风权限…") }
            if model.phase == .uploading { ProgressView("正在上传录音…") }
            if model.phase == .transcribing { ProgressView("正在转写…") }
            if model.fileURL != nil, !model.isBusy, model.phase != .done {
                // 只有中断或失败留下的草稿需要此按钮；正常停录已经自动提交，无需再点一次。
                Button(model.result == nil ? "继续上传并转写" : "重试转写") { Task { await model.submit() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSubmit)
                    .accessibilityIdentifier("lesson.speaking.submit")
            }
            if model.canReviewResult {
                // 尚未启动新录音时旧结果仍有效，用户可以直接取消重录并继续下一句。
                Button("返回已有对比") { model.reviewResult() }
                    .accessibilityIdentifier("lesson.speaking.review")
            }
            if model.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("前往系统设置开启麦克风") { openURL(url) }
            }
            if let message = model.capabilityMessage {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                Button("重试跟读服务") { Task { await model.refreshCapability() } }
                    .disabled(model.isChecking)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func historySection(target: SpeakingTarget) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            HStack {
                Text("本句历史录音").fontWeight(.semibold)
                Spacer()
                Button("刷新") { Task { await model.refreshHistory() } }
                    .disabled(model.isLoadingHistory)
            }
            Text("仅显示当前课文版本的本句录音；服务最多返回最近 100 条。")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(Tokens.Colors.textSecondary)
            if model.isLoadingHistory { ProgressView("正在加载历史录音…") }
            if let message = model.historyMessage { Text(message) }
            let recordings = model.recordings(for: target)
            if recordings.isEmpty, !model.isLoadingHistory, model.historyMessage == nil { Text("本句暂无历史录音。") }
            ForEach(recordings) { recording in
                DisclosureGroup {
                    RecordingComparisonView(recording: recording)
                } label: {
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(recording.createdAt)
                        Text("\(LessonTimeline.timeText(milliseconds: recording.durationMs)) · \(statusText(recording.status))")
                            .foregroundStyle(Tokens.Colors.textSecondary)
                    }
                    .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                }
            }
        }
    }

    private func statusText(_ status: String) -> String {
        switch status {
        case "COMPLETED": return "转写完成"
        case "PROCESSING": return "转写中"
        case "UNAVAILABLE": return "转写不可用"
        case "FAILED": return "转写失败"
        default: return "待转写"
        }
    }
}

/// 对比沿用 TranscriptComparison 的逐词规则；原句取录音快照，避免新版课文解释旧版结果。
@MainActor
private struct RecordingComparisonView: View {
    let recording: LessonRecording

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text("原句").fontWeight(.semibold)
            Text(recording.expectedText).textSelection(.enabled)
            Text("转写文本").fontWeight(.semibold)
            if recording.status == "COMPLETED", let transcript = recording.transcript {
                Text(transcript.isEmpty ? "（未识别到文本）" : transcript).textSelection(.enabled)
                differences(transcript)
            } else {
                Text("尚无可用的转写文本。")
            }
        }
        .padding(.vertical, Tokens.Spacing.xs)
    }

    @ViewBuilder
    private func differences(_ transcript: String) -> some View {
        let comparison = TranscriptComparison(expected: recording.expectedText, actual: transcript)
        if comparison.isTooLong {
            Text("文本较长，请直接对照原句与转写文本。")
        } else if comparison.differences.isEmpty {
            Text("忽略大小写与标点后，文本一致。")
        } else {
            Text("逐词对比（原词 → 转写词）").fontWeight(.semibold)
            // Text 拼接会自然换行；差异同时用红色、下划线和文字标签表达，不能只依赖颜色。
            // 缺词没有对应转写字符，因此显式插入“缺”标签，VoiceOver 也能读到错误类型。
            comparison.changes.reduce(Text("")) { text, change in
                let token: Text
                switch change.kind {
                case .equal:
                    token = Text("\(change.actual ?? "") ")
                case .replacement:
                    token = Text("[\(change.expected ?? "") → \(change.actual ?? "")] ").foregroundColor(.red).underline()
                case .missing:
                    token = Text("[缺：\(change.expected ?? "")] ").foregroundColor(.red).underline()
                case .extra:
                    token = Text("[多：\(change.actual ?? "")] ").foregroundColor(.red).underline()
                }
                return text + token
            }
            .textSelection(.enabled)
            .accessibilityIdentifier("lesson.speaking.wordComparison")
        }
    }
}

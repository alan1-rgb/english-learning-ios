import SwiftUI
import UIKit

/// 面板由课文统一持有模型，LazyVStack 暂时回收某个句子视图时不会丢失录音草稿。
@MainActor
struct LessonSpeakingView: View {
    @ObservedObject var model: LessonSpeakingModel
    let target: SpeakingTarget
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var pulse = false

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            HStack {
                Text("逐句跟读").fontWeight(.semibold)
                Spacer()
                Button("收起") { model.close() }
            }
            Text(target.text).textSelection(.enabled)
            Text(LessonSpeakingModel.comparisonNotice)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)

            recorderControls
            if let message = model.message {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                    .accessibilityIdentifier("lesson.speaking.message")
            }
            if model.permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("前往系统设置开启麦克风") { openURL(url) }
            }
            if let message = model.capabilityMessage {
                Text(message).foregroundStyle(Tokens.Colors.textSecondary)
                Button("重试跟读服务") { Task { await model.refreshCapability() } }
                    .disabled(model.isChecking)
            }
            if model.phase == .done, let recording = model.result {
                RecordingComparisonView(recording: recording)
            }
            historySection
        }
        .padding(Tokens.Spacing.md)
        .background(Tokens.Colors.card, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: Tokens.Radius.card)
                .stroke(Tokens.Colors.primary.opacity(0.3), lineWidth: 1)
        }
        .onChange(of: model.phase) { phase in pulse = phase == .recording }
        .onAppear {
            pulse = model.phase == .recording
            // 历史属于整篇课文；面板切句时允许同一请求完成，避免旧 task 取消后新面板漏掉加载。
            Task { await model.refreshHistory() }
        }
        .accessibilityIdentifier("lesson.speaking.panel")
    }

    private var recorderControls: some View {
        VStack(spacing: Tokens.Spacing.sm) {
            // 参考图中的柔和光晕与中央圆形按钮。波形取自真实麦克风采样，不伪造识别结果。
            HStack(alignment: .center, spacing: Tokens.Spacing.xxs) {
                ForEach(Array(model.levels.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(Tokens.Colors.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: reduceMotion ? 8 : 4 + CGFloat(level) * 44)
                }
            }
            .frame(height: 52)
            .animation(reduceMotion ? nil : Tokens.Motion.standard, value: model.levels)
            .accessibilityHidden(true)

            Text(LessonTimeline.timeText(milliseconds: model.durationMs))
                .monospacedDigit()
                .designFont(Tokens.Typography.titleSize, relativeTo: .title)
                .scaleEffect(pulse && !reduceMotion ? 1.03 : 1)
                .animation(pulse && !reduceMotion ? Tokens.Motion.recordingPulse.repeatForever(autoreverses: true) : nil, value: pulse)
                .accessibilityLabel("录音时长 \(model.durationMs / 1_000) 秒")
            Text("最长 \(model.maximumDurationMs / 1_000) 秒")
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption)
                .foregroundStyle(Tokens.Colors.textSecondary)

            HStack(spacing: Tokens.Spacing.lg) {
                Button { model.togglePlayback() } label: {
                    Label(model.isPlaying ? "停止回放" : "回放录音", systemImage: model.isPlaying ? "stop.fill" : "play.fill")
                }
                .disabled(model.fileURL == nil || model.isBusy || model.isRequestingPermission)
                .accessibilityIdentifier("lesson.speaking.playback")

                Button {
                    if model.phase == .recording { model.stopRecording() }
                    else { Task { await model.startRecording() } }
                } label: {
                    Image(systemName: model.phase == .recording ? "stop.fill" : "mic.fill")
                        .font(.title2)
                        .frame(width: 64, height: 64)
                        .foregroundStyle(Tokens.Colors.onPrimary)
                        .background(Tokens.Colors.primary, in: Circle())
                        .shadow(color: Tokens.Colors.primary.opacity(pulse ? 0.35 : 0), radius: pulse ? 20 : 4)
                }
                .disabled(model.phase != .recording && !model.canRecord)
                .accessibilityLabel(model.phase == .recording ? "停止录音" : (model.fileURL == nil ? "开始录音" : "重新录音"))
                .accessibilityHint(model.fileURL == nil ? "录制当前句跟读" : "开始成功后替换本句上一次本地录音")
                .accessibilityIdentifier("lesson.speaking.record")
            }
            if model.isRequestingPermission { ProgressView("等待麦克风权限…") }
            if model.phase == .uploading { ProgressView("正在上传录音…") }
            if model.phase == .transcribing { ProgressView("正在转写…") }
            if model.fileURL != nil, model.phase != .done {
                Button(model.result == nil ? "上传并转写" : "重试转写") { Task { await model.submit() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canSubmit)
                    .accessibilityIdentifier("lesson.speaking.submit")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var historySection: some View {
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

/// 原句使用录音自己的 expectedText 快照，避免课文更新后拿新版句子解释旧版录音。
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
            Text(LessonSpeakingModel.comparisonNotice)
                .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                .foregroundStyle(Tokens.Colors.textSecondary)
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
            Text("文本差异（忽略大小写与单词间标点）").fontWeight(.semibold)
            // 使用明确文字说明替换、缺少、多出；无色觉或 VoiceOver 用户也能理解差异。
            ForEach(Array(comparison.differences.enumerated()), id: \.offset) { _, change in
                switch change.kind {
                case .replacement:
                    Text("文本不同：\(change.expected ?? "") → \(change.actual ?? "")")
                case .missing:
                    Text("转写缺少：\(change.expected ?? "")")
                case .extra:
                    Text("转写多出：\(change.actual ?? "")")
                case .equal:
                    EmptyView()
                }
            }
        }
    }
}

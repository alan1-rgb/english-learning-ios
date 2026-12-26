import SwiftUI
import UIKit

/// 常驻播放器直接观察 audio，播放状态、循环模式和倍速变化都能立即刷新。
/// 页面只需传入课文模型、倍速面板回调和循环回调；切句、播放及循环均由这里复用既有模型动作。
@MainActor
struct LessonPlayerControls: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: LessonModel
    @ObservedObject var audio: LessonAudioPlayer
    let lookAhead: Bool
    let autoNext: Bool
    let showSpeed: () -> Void
    let onLoopChange: (LessonLoopMode) -> Void
    @State private var sliderDraft = LessonSentenceSliderDraft()

    var body: some View {
        VStack(spacing: 0) {
            progressArea
            transportRow
                .padding(.top, 5)
                .padding(.bottom, 2)
        }
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .buttonStyle(.plain)
        .foregroundStyle(palette.accentText.color)
        .tint(palette.accentText.color)
        .background(palette.background.color)
        .overlay(alignment: .top) {
            // 分隔线覆盖在通栏顶部，不额外占一行，也不在内部累加底部安全区。
            Rectangle().fill(palette.textPrimary.color.opacity(0.12)).frame(height: 0.5)
                .allowsHitTesting(false)
        }
        .lessonPlayerMeasured("container")
        .onChange(of: model.lesson?.version) { _ in sliderDraft.cancel() }
        .onChange(of: model.lessonId) { _ in sliderDraft.cancel() }
        .onChange(of: sentenceCount) { _ in sliderDraft.cancel() }
        .onChange(of: model.isActive) { active in
            if !active { sliderDraft.cancel() }
        }
        .onDisappear { sliderDraft.cancel() }
    }

    /// 时间标签各占一半，中央的细滑条独占下一行；这样时间位数变化不会推动滑条或按钮。
    private var progressArea: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(elapsedTimeText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("lesson.player.elapsedTime")
                    .lessonPlayerMeasured("elapsedTime")
                Text(durationTimeText)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .accessibilityIdentifier("lesson.player.durationTime")
                    .lessonPlayerMeasured("durationTime")
            }
            .font(.system(size: 12, weight: .regular, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(palette.textSecondary.color)
            .frame(height: 16)

            sentenceSlider
                .padding(.top, 2)
        }
        .padding(.vertical, 3)
        .lessonPlayerMeasured("progress")
    }

    private var sentenceSlider: some View {
        Slider(
            value: Binding(
                get: { sliderDraft.position(currentIndex: model.currentSentenceIndex) },
                // 触摸移动只写草稿，不反复开播；播放 tick 也不会覆盖手指正在选的位置。
                set: { sliderDraft.update($0) }
            ),
            in: 0...Double(max(1, sentenceCount - 1)),
            step: 1,
            onEditingChanged: { editing in
                if editing {
                    sliderDraft.begin(currentIndex: model.currentSentenceIndex)
                } else {
                    sliderDraft.finish(enabled: canSelectSentence, count: sentenceCount, select: selectSentence)
                }
            }
        )
        // 空课和单句只禁用交互，仍保留滑条的整行宽度。
        .frame(minWidth: 0, maxWidth: .infinity)
        .disabled(!canSelectSentence || sentenceCount < 2)
        .accessibilityLabel("选择句子")
        .accessibilityValue(sentenceCountText)
        // VoiceOver 使用独立的单步提交入口，避免依赖系统是否发送触摸编辑回调。
        .accessibilityAdjustableAction { direction in
            // 先清除触摸草稿，辅助功能调整后显示模型的最新索引。
            sliderDraft.cancel()
            adjustSentence(direction)
        }
        .lessonPlayerMeasured("sentenceSlider")
    }

    private var transportRow: some View {
        HStack(spacing: 0) {
            rateButton
            stepButton(.previousSentence, title: "上一句", symbol: "backward.fill")
            Button { perform(.playPause) } label: {
                Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 27))
                    .foregroundStyle(palette.onPrimary.color)
                    .frame(width: 54, height: 54)
                    .background(palette.primaryFill.color, in: Circle())
                    .contentShape(Circle())
            }
            .disabled(!isEnabled(.playPause))
            .opacity(isEnabled(.playPause) ? 1 : 0.4)
            .accessibilityLabel(audio.isPlaying ? "暂停" : "播放")
            .lessonPlayerMeasured("playPause")
            .frame(minWidth: 0, maxWidth: .infinity)
            .lessonPlayerMeasured("playColumn")
            stepButton(.nextSentence, title: "下一句", symbol: "forward.fill")
            loopButton
        }
        .lessonPlayerMeasured("transportRow")
    }

    /// 倍速显示在固定的第一个槽位；数字变化时不会改变五个按钮的列宽。
    private var rateButton: some View {
        Button { perform(.rate) } label: {
            Text("\(audio.rate.formatted())×")
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled(.rate))
        .opacity(isEnabled(.rate) ? 1 : 0.4)
        .accessibilityLabel("朗读倍速")
        .accessibilityValue("\(audio.rate.formatted()) 倍")
        .lessonPlayerMeasured("rate")
    }

    /// 循环模式只通过固定宽度图标和颜色表达，避免「单句／整篇」文字改变按钮宽度。
    private var loopButton: some View {
        Button { perform(.loop) } label: {
            Image(systemName: audio.loopMode.systemImage)
                .font(.system(size: 19))
                .foregroundStyle(audio.loopMode == .off ? palette.accentText.color : palette.primaryFill.color)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled(.loop))
        .opacity(isEnabled(.loop) ? 1 : 0.4)
        .accessibilityLabel("循环模式")
        .accessibilityValue(audio.loopMode.title)
        .accessibilityHint("切换关闭、单句循环和整篇循环")
        .lessonPlayerMeasured("loop")
    }

    private func stepButton(_ action: LessonPlayerAction, title: String, symbol: String) -> some View {
        Button { perform(action) } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).font(.system(size: 21))
                Text(title)
                    .designFont(16 * 0.76, relativeTo: .caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 52)
            .contentShape(Rectangle())
        }
        .disabled(!isEnabled(action))
        .opacity(isEnabled(action) ? 1 : 0.4)
        .accessibilityLabel(title)
        .lessonPlayerMeasured(action.rawValue)
    }

    var sentenceCount: Int { model.lesson?.sentences.count ?? 0 }
    var sentenceCountText: String {
        "第 \(sentenceCount == 0 ? 0 : model.currentSentenceIndex + 1) / \(sentenceCount) 句"
    }
    var elapsedTimeText: String { LessonTimeline.timeText(milliseconds: audio.positionMs) }
    var durationTimeText: String {
        audio.durationMs > 0 ? LessonTimeline.timeText(milliseconds: audio.durationMs) : "--:--"
    }
    private var canSelectSentence: Bool { model.isActive && sentenceCount > 0 }
    private var canControlAudio: Bool { model.media != nil && audio.isReady }
    /// 按钮和无障碍共用边界判断；禁用时仍占据固定槽位，动作入口也拦截过期点击。
    func isEnabled(_ action: LessonPlayerAction) -> Bool {
        switch action {
        case .previousSentence: return canSelectSentence && model.currentSentenceIndex > 0
        case .nextSentence: return canSelectSentence && model.currentSentenceIndex + 1 < sentenceCount
        case .playPause, .loop, .rate: return canControlAudio
        }
    }

    /// 正式按钮调用的唯一动作入口，测试也可逐次计数，防止视图重绘导致重复提交。
    func perform(_ action: LessonPlayerAction) {
        guard isEnabled(action) else { return }
        switch action {
        case .previousSentence: selectSentence(model.currentSentenceIndex - 1)
        case .nextSentence: selectSentence(model.currentSentenceIndex + 1)
        case .playPause: model.togglePlayback(autoNext: autoNext)
        case .rate: showSpeed()
        case .loop:
            model.cycleLoopMode(autoNext: autoNext)
            // 回调读取模型切换后的真实模式，页面据此显示反馈并同步偏好。
            onLoopChange(audio.loopMode)
        }
    }

    /// VoiceOver 与前后句按钮共享同一入口，每次调整只提交一个相邻原始索引。
    func adjustSentence(_ direction: AccessibilityAdjustmentDirection) {
        switch direction {
        case .increment: perform(.nextSentence)
        case .decrement: perform(.previousSentence)
        @unknown default: break
        }
    }

    private func selectSentence(_ index: Int) {
        Self.selectSentence(index, model: model, lookAhead: lookAhead, autoNext: autoNext)
    }

    /// 列表、步进和按句滑条传入同一个原始索引，不能把句号当成毫秒 seek。
    /// 保留原模型的自动播放/TTS 分流；这里只补上无时间轴时停止旧音频的既有保护。
    static func selectSentence(_ index: Int, model: LessonModel, lookAhead: Bool, autoNext: Bool) {
        guard model.isActive, let lesson = model.lesson, lesson.sentences.indices.contains(index) else { return }
        if model.media != nil || model.isLoadingAudio, !lesson.sentences[index].hasTiming {
            model.suspend()
        }
        model.selectSentence(index, lookAhead: lookAhead, autoNext: autoNext)
    }
}

/// 枚举只描述五个播放器入口，不保存任何播放状态；原有模型仍是状态的唯一来源。
enum LessonPlayerAction: String {
    case rate, previousSentence, playPause, nextSentence, loop
}

/// 触摸拖动的临时值与模型索引分开，抬手仅提交一次；取消和重复结束回调都不提交。
struct LessonSentenceSliderDraft {
    private(set) var isDragging = false
    private var draft: Double?

    func position(currentIndex: Int) -> Double { draft ?? Double(currentIndex) }

    mutating func begin(currentIndex: Int) {
        guard !isDragging else { return }
        isDragging = true
        // 某些系统版本先发送 Binding 写入，再通知开始拖动；不能丢掉已经收到的值。
        if draft == nil { draft = Double(currentIndex) }
    }

    mutating func update(_ value: Double) { draft = value }

    mutating func finish(enabled: Bool, count: Int, select: (Int) -> Void) {
        let value = draft
        let shouldSubmit = isDragging && enabled && count > 1
        cancel()
        guard shouldSubmit, let value = value, value.isFinite else { return }
        // 先限制在句索引范围内，再转整数，空课和越界值都不会传入模型。
        select(Int(min(max(0, value.rounded()), Double(count - 1))))
    }

    mutating func cancel() {
        isDragging = false
        draft = nil
    }
}

private extension View {
    /// Debug 中的透明背景仅报告控件最终几何，不参与排版或触摸；发布版保留无障碍标识。
    func lessonPlayerMeasured(_ identifier: String) -> some View {
        accessibilityIdentifier("lesson.player.\(identifier)")
            .background {
                #if DEBUG
                LessonPlayerMeasurementAnchor(identifier: identifier).allowsHitTesting(false)
                #endif
            }
    }
}

#if DEBUG
private struct LessonPlayerMeasurementAnchor: UIViewRepresentable {
    let identifier: String
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityIdentifier = "lesson.player.measure.\(identifier)"
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.accessibilityIdentifier = "lesson.player.measure.\(identifier)"
    }
}
#endif

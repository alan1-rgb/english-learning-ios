import SwiftUI
import UIKit

/// 常驻播放器直接观察 audio，播放状态、循环模式和倍速变化都能立即刷新。
/// 外层页面负责安全区、提示与面板；这里仅排列顶行、按句滑条和五个播放按钮。
@MainActor
struct LessonPlayerControls: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: LessonModel
    @ObservedObject var navigation: LessonNavigationModel
    @ObservedObject var audio: LessonAudioPlayer
    let lookAhead: Bool
    let autoNext: Bool
    let showSentences: () -> Void
    let showSpeed: () -> Void
    let onLoopChange: (LessonLoopMode) -> Void
    @State private var sliderDraft = LessonSentenceSliderDraft()

    var body: some View {
        VStack(spacing: 0) {
            topRow
            sentenceSlider
                .padding(.vertical, 3)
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

    private var topRow: some View {
        HStack(spacing: 4) {
            HStack(spacing: 4) {
                Text(sentenceCountText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .monospacedDigit()
                    .lessonPlayerMeasured("sentenceCount")
                // 无论是否加载，都保留 16×16 的位置；转圈不能挤动句数和旁边的按钮。
                ZStack {
                    if isLoading {
                        ProgressView().controlSize(.mini).tint(palette.accentText.color)
                            .accessibilityLabel("音频加载中")
                            .accessibilityIdentifier("lesson.player.loading")
                    }
                }
                .frame(width: 16, height: 16)
                .lessonPlayerMeasured("loadingSlot")
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            topButton(.sentences, title: "选句") {
                HStack(spacing: 4) {
                    Image(systemName: "list.bullet").font(.system(size: 17))
                    Text("选句")
                }
            }
            topButton(.loop, title: "循环模式") {
                HStack(spacing: 4) {
                    Image(systemName: audio.loopMode.systemImage).font(.system(size: 18))
                    // 保留三态：整篇循环必须明确显示，不能被误认为已关闭。
                    if audio.loopMode != .off {
                        Text(audio.loopMode == .sentence ? "单句" : "整篇")
                    }
                }
                .foregroundStyle(palette.accentText.color)
                .frame(minWidth: 44, minHeight: 44)
                .background(audio.loopMode == .off ? Color.clear : palette.surfaceBlue.color,
                            in: RoundedRectangle(cornerRadius: 14))
            }
            .accessibilityValue(audio.loopMode.title)
            .accessibilityHint("切换关闭、单句循环和整篇循环")
            topButton(.rate, title: "朗读倍速") {
                Text("\(audio.rate.formatted())×")
            }
            .accessibilityValue("\(audio.rate.formatted()) 倍")
        }
        // 句数以外的三个链接使用原型 0.85em，尽量给窄屏下的三位数句号留出空间。
        .designFont(16 * 0.85, relativeTo: .body)
        .lessonPlayerMeasured("topRow")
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
        .lessonPlayerMeasured("progress")
    }

    private var transportRow: some View {
        HStack(spacing: 0) {
            stepButton(.previousLesson, title: "上一课", symbol: "backward.end.fill")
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
            stepButton(.nextLesson, title: "下一课", symbol: "forward.end.fill")
        }
        .lessonPlayerMeasured("transportRow")
    }

    private func topButton<Label: View>(_ action: LessonPlayerAction, title: String,
                                        @ViewBuilder label: () -> Label) -> some View {
        Button { perform(action) } label: {
            label()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(!isEnabled(action))
        .opacity(isEnabled(action) ? 1 : 0.4)
        .accessibilityLabel(title)
        .lessonPlayerMeasured(action.rawValue)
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
        .frame(minWidth: 0, maxWidth: .infinity)
        .disabled(!isEnabled(action))
        .opacity(isEnabled(action) ? 1 : 0.4)
        .accessibilityLabel(title)
        .lessonPlayerMeasured(action.rawValue)
    }

    var sentenceCount: Int { model.lesson?.sentences.count ?? 0 }
    var sentenceCountText: String {
        "第 \(sentenceCount == 0 ? 0 : model.currentSentenceIndex + 1) / \(sentenceCount) 句"
    }
    private var canSelectSentence: Bool { model.isActive && sentenceCount > 0 }
    private var canControlAudio: Bool { model.media != nil && audio.isReady }
    private var isLoading: Bool {
        model.isLoading || model.isLoadingAudio ||
        (model.media != nil && !audio.isReady && audio.errorMessage == nil && model.audioErrorMessage == nil)
    }

    /// 按钮和无障碍共用边界判断；禁用时保留原位置，动作入口也拦截过期点击。
    func isEnabled(_ action: LessonPlayerAction) -> Bool {
        switch action {
        case .previousLesson: return navigation.previous != nil
        case .nextLesson: return navigation.next != nil
        case .previousSentence: return canSelectSentence && model.currentSentenceIndex > 0
        case .nextSentence: return canSelectSentence && model.currentSentenceIndex + 1 < sentenceCount
        case .playPause, .loop, .rate: return canControlAudio
        case .sentences: return canSelectSentence
        }
    }

    /// 正式按钮调用的唯一动作入口，测试也可逐次计数，防止视图重绘导致重复提交。
    func perform(_ action: LessonPlayerAction) {
        guard isEnabled(action) else { return }
        switch action {
        case .previousLesson:
            if let target = navigation.previous { changeLesson(target.id) }
        case .nextLesson:
            if let target = navigation.next { changeLesson(target.id) }
        case .previousSentence: selectSentence(model.currentSentenceIndex - 1)
        case .nextSentence: selectSentence(model.currentSentenceIndex + 1)
        case .playPause: model.togglePlayback(autoNext: autoNext)
        case .sentences: showSentences()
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

    private func changeLesson(_ id: String) {
        // 切课前立即停音并提交旧进度，不等待 SwiftUI 稍后发出的页面消失通知。
        model.deactivate()
        navigation.select(id)
    }
}

/// 枚举只描述播放器入口，不保存任何播放状态；原有模型仍是状态的唯一来源。
enum LessonPlayerAction: String {
    case previousLesson, previousSentence, playPause, nextSentence, nextLesson
    case sentences, loop, rate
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

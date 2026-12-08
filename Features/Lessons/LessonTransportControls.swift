import SwiftUI

/// 常驻运输控件直接观察音频对象，倍速、循环等子对象状态变化会立即刷新按钮。
/// 句子仍走 selectSentence 的现有分流：有媒体定位原音频，确认无媒体才尝试单句 TTS。
@MainActor
struct LessonTransportControls: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var navigation: LessonNavigationModel
    @ObservedObject private var audio: LessonAudioPlayer
    let lookAhead: Bool
    let autoNext: Bool

    init(model: LessonModel, navigation: LessonNavigationModel, lookAhead: Bool, autoNext: Bool) {
        self.model = model
        self.navigation = navigation
        self.audio = model.audio
        self.lookAhead = lookAhead
        self.autoNext = autoNext
    }

    var body: some View {
        VStack(spacing: Tokens.Spacing.xxs) {
            // 图标保持至少 44pt 的点击区域；文字说明通过 VoiceOver 标签提供。
            // 倍速单独占一行，避免小屏设备把六个控件挤在同一行。
            HStack(spacing: Tokens.Spacing.xs) {
                transportButton("上一课", symbol: "backward.end.fill", identifier: "previousLesson",
                                enabled: navigation.previous != nil) {
                    if let target = navigation.previous { changeLesson(target.id) }
                }
                Spacer(minLength: 0)
                transportButton("上一句", symbol: "backward.fill", identifier: "previousSentence",
                                enabled: model.isActive && model.currentSentenceIndex > 0) {
                    selectSentence(model.currentSentenceIndex - 1)
                }
                Spacer(minLength: 0)
                transportButton("下一句", symbol: "forward.fill", identifier: "nextSentence",
                                enabled: model.isActive && model.currentSentenceIndex + 1 < (model.lesson?.sentences.count ?? 0)) {
                    selectSentence(model.currentSentenceIndex + 1)
                }
                Spacer(minLength: 0)
                transportButton("下一课", symbol: "forward.end.fill", identifier: "nextLesson",
                                enabled: navigation.next != nil) {
                    if let target = navigation.next { changeLesson(target.id) }
                }
            }
            HStack(spacing: Tokens.Spacing.md) {
                Button { audio.toggleLooping() } label: {
                    Label(audio.isLooping ? "循环开" : "循环关", systemImage: "repeat")
                        .frame(minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .accessibilityLabel("整篇循环")
                .accessibilityValue(audio.isLooping ? "开启" : "关闭")
                .accessibilityIdentifier("lesson.player.loop")
                Spacer(minLength: 0)
                Menu {
                    Picker("播放倍速", selection: Binding(get: { audio.rate }, set: audio.setRate)) {
                        ForEach(LessonAudioPlayer.supportedRates, id: \.self) { rate in
                            Text("\(rate.formatted())×").tag(rate)
                        }
                    }
                } label: {
                    Text("\(audio.rate.formatted())× 倍速")
                        .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
                }
                .accessibilityLabel("播放倍速")
                .accessibilityValue("\(audio.rate.formatted()) 倍")
                .accessibilityIdentifier("lesson.player.rate")
            }
            // 无媒体与下载未完成时仍看得见设置，但不能把音频倍速/循环误用到 TTS。
            .disabled(model.media == nil || !audio.isReady)
            if let message = navigation.errorMessage {
                Text(message)
                Button("重试课程目录") { Task { await navigation.load() } }
                    .disabled(navigation.isLoading)
            }
        }
        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline)
        .tracking(Tokens.Typography.labelSmall.letterSpacing)
    }

    private func selectSentence(_ index: Int) {
        guard let lesson = model.lesson, lesson.sentences.indices.contains(index) else { return }
        if model.media != nil || model.isLoadingAudio, !lesson.sentences[index].hasTiming {
            // 没有时间轴无法定位原音频；先停止旧声音和待开播意图，再调用既有选句入口。
            // 这样上一句/下一句仍能改变阅读位置，不会被旧句播放 tick 立即拉回。
            model.suspend()
        }
        model.selectSentence(index, lookAhead: lookAhead, autoNext: autoNext)
    }

    private func changeLesson(_ id: String) {
        // 点击当刻先停止声音并提交旧课进度，再替换内页；不依赖 SwiftUI 稍后的消失回调。
        model.deactivate()
        navigation.select(id)
    }

    private func transportButton(_ title: String, symbol: String, identifier: String,
                                 enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(minWidth: Tokens.TabBar.minimumTouchSize, minHeight: Tokens.TabBar.minimumTouchSize)
        }
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityIdentifier("lesson.player.\(identifier)")
    }
}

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
        // 七个控件采用相同的弹性宽度，间距设为 0，让可用空间全部成为按钮的点击区域。
        // 不设置 44pt 最小宽度：标准 375pt 屏幕可达到该宽度，320pt 小屏则等比例收窄、不换行。
        HStack(spacing: 0) {
            transportButton("上一课", symbol: "backward.end.fill", identifier: "previousLesson",
                            enabled: navigation.previous != nil) {
                if let target = navigation.previous { changeLesson(target.id) }
            }
            transportButton("上一句", symbol: "backward.fill", identifier: "previousSentence",
                            enabled: model.isActive && model.currentSentenceIndex > 0) {
                selectSentence(model.currentSentenceIndex - 1)
            }
            transportButton(audio.isPlaying ? "暂停" : "播放",
                            symbol: audio.isPlaying ? "pause.fill" : "play.fill", identifier: "playPause",
                            enabled: canControlAudio) {
                // 播放范围仍由模型决定，确保自动下一句与单句循环使用同一套规则。
                model.togglePlayback(autoNext: autoNext)
            }
            transportButton("下一句", symbol: "forward.fill", identifier: "nextSentence",
                            enabled: model.isActive && model.currentSentenceIndex + 1 < (model.lesson?.sentences.count ?? 0)) {
                selectSentence(model.currentSentenceIndex + 1)
            }
            transportButton("下一课", symbol: "forward.end.fill", identifier: "nextLesson",
                            enabled: navigation.next != nil) {
                if let target = navigation.next { changeLesson(target.id) }
            }
            transportButton("循环模式", symbol: audio.loopMode.systemImage, identifier: "loop",
                            enabled: canControlAudio) {
                // 使用页面模型切换三态循环，不能只改音频开关，否则会漏掉当前句的时间轴检查。
                model.cycleLoopMode(autoNext: autoNext)
            }
            .accessibilityValue(audio.loopMode.title)
            .accessibilityHint("切换关闭、单句循环和整篇循环")
            Menu {
                Picker("播放倍速", selection: Binding(get: { audio.rate }, set: audio.setRate)) {
                    ForEach(LessonAudioPlayer.supportedRates, id: \.self) { rate in
                        Text("\(rate.formatted())×").tag(rate)
                    }
                }
            } label: {
                // 只显示当前倍率，完整用途交给无障碍标签；长倍率和大字号也不会挤出独立一行。
                Text("\(audio.rate.formatted())×")
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                    .contentShape(Rectangle())
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            .disabled(!canControlAudio)
            .opacity(canControlAudio ? 1 : 0.4)
            .accessibilityLabel("播放倍速")
            .accessibilityValue("\(audio.rate.formatted()) 倍")
            .accessibilityIdentifier("lesson.player.rate")
        }
        .buttonStyle(.plain)
        .designFont(Tokens.Typography.labelSmall.size, relativeTo: .subheadline)
        .tracking(Tokens.Typography.labelSmall.letterSpacing)
    }

    private var canControlAudio: Bool {
        // 无媒体与下载未完成时仍展示控制栏，但播放、循环和倍速不可用于 TTS 朗读。
        model.media != nil && audio.isReady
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
                // 图标限制在 20pt 内，再放进弹性点击框；最小宽度为 0，避免符号撑宽整行。
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 20, maxHeight: 20)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: Tokens.TabBar.minimumTouchSize)
                .contentShape(Rectangle())
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
        .accessibilityIdentifier("lesson.player.\(identifier)")
    }
}

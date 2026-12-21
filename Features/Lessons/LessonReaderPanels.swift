import SwiftUI
import UIKit

/// 一个课文页同时只显示一个底部面板。查词携带选区，练习的目标则由原有句操作状态管理。
enum LessonReaderPanel: Equatable {
    case options, sentences, speed, practice
    case lookup(LessonLookupSelection)
}

@MainActor
final class LessonReaderPanels: ObservableObject {
    @Published var active: LessonReaderPanel?
    @Published private(set) var actions = LessonSentenceActionState()
    var index: Int? { actions.expandedIndex }
    var lookup: LessonLookupSelection? {
        if case .lookup(let selection) = active { return selection }
        return nil
    }

    var title: String {
        switch active {
        case .options: return "阅读偏好"
        case .sentences: return "选择句子"
        case .speed: return "朗读倍速"
        case .lookup: return "课文查词"
        case .practice: return index.map { "第 \($0 + 1) 句 · 单句练习" } ?? ""
        case nil: return ""
        }
    }

    func lookUp(_ selection: LessonLookupSelection, model: LessonModel) {
        guard model.isActive, model.lesson?.sentences.indices.contains(selection.sentenceIndex) == true else { return }
        // 拖动手柄只更新查询，首次点词才暂停正文。不能用选句来暂停，它还会重新开播。
        if lookup == nil { model.suspend() }
        active = .lookup(selection)
    }

    func practice(_ index: Int, model: LessonModel, initial: LessonSentenceActionTab = .examples) {
        guard model.isActive, let lesson = model.lesson, lesson.sentences.indices.contains(index) else { return }
        model.suspend()
        actions.toggleSentence(index) { closeActionContent(model) }
        guard actions.expandedIndex != nil else { active = nil; return }
        active = .practice
        if initial != .examples { select(initial, model: model) }
    }

    func select(_ tab: LessonSentenceActionTab, model: LessonModel) {
        guard model.isActive, let lesson = model.lesson, let index = index,
              lesson.sentences.indices.contains(index), actions.selectedTab != tab else { return }
        actions.select(tab) { closeActionContent(model) }
        switch tab {
        case .speaking: model.openSpeaking(index)
        case .explanation: model.explanation.open(LessonExplanationTarget(lesson: lesson, index: index))
        // 例句等能力就绪后由对应视图加载，听写必须等用户再点确认按钮。
        case .examples, .dictation: break
        }
    }

    // 跟读模型已自行保存上一句并选择了新目标。这里只同步标签状态，不能再关闭刚切好的录音。
    func followSpeaking(_ target: SpeakingTarget, lesson: LessonDetail) {
        guard active == .practice, actions.selectedTab == .speaking, target.contentVersion == lesson.version,
              lesson.sentences.indices.contains(target.sentenceIndex), target.sentenceIndex != index else { return }
        actions.toggleSentence(target.sentenceIndex) {}
        actions.select(.speaking) {}
    }

    func close(model: LessonModel) {
        if active == .practice { actions.close { closeActionContent(model) } }
        active = nil
    }

    private func closeActionContent(_ model: LessonModel) {
        model.examples.close()
        model.explanation.close()
        // 同课的跟读模型可以跨入口共享。已失活的旧页面不能关闭新页面的录音。
        if model.isActive, model.speaking.target != nil { model.speaking.close() }
    }
}

/// 测量内部内容的自然高度，短面板贴底展示，内容过长才让 ScrollView 在面板内滚动。
struct LessonPanelFrame<Content: View>: View {
    let title: String
    let selectionRect: CGRect
    let close: () -> Void
    let reveal: (CGRect) -> Void
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat?

    var body: some View {
        GeometryReader { area in
            let bottom = area.size.width <= 540 ? max(0, 15 - area.safeAreaInsets.bottom) : 23
            let limit = area.size.height * 0.87
            let actual = min(height ?? limit, limit)
            let card = CGRect(x: 0, y: area.size.height - actual, width: area.size.width, height: actual)
            ZStack(alignment: .bottom) {
                // 遮罩单独接收点击，点在面板内的空白处也不会触发遮罩或底层播放器。
                Tokens.Colors.textPrimary.opacity(1.0 / 3)
                    .contentShape(LessonLookupDismissShape(selectionRect: selectionRect), eoFill: true)
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
                ScrollView {
                    VStack(spacing: 0) {
                        // 仅把手响应下滑，让内部滚动和录音操作不受关闭手势干扰。
                        Capsule().fill(Tokens.Colors.textPrimary.opacity(0.2)).frame(width: 38, height: 5)
                            .padding(.bottom, 6).padding(.horizontal, 18).contentShape(Rectangle())
                            .gesture(DragGesture().onEnded { drag in
                                if drag.translation.height > 0 && drag.translation.height > abs(drag.translation.width) { close() }
                            })
                        HStack {
                            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button(action: close) {
                                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel("关闭")
                            .keyboardShortcut(.cancelAction)
                        }
                        content()
                    }
                    .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, bottom)
                    .background(GeometryReader { inner in
                        Color.clear.preference(key: LessonPanelHeight.self, value: inner.size.height)
                    })
                }
                .frame(height: actual)
                .onPreferenceChange(LessonPanelHeight.self) { if $0 > 0 { height = $0 } }
                .background(Tokens.Colors.background)
                .clipShape(LessonPanelCorners())
                .accessibilityAddTraits(.isModal)
                .accessibilityAction(.escape, close)
                .onChange(of: area.size) { _ in if height != nil { reveal(card) } }
                .onChange(of: selectionRect) { _ in if height != nil { reveal(card) } }
                .onChange(of: height) { _ in reveal(card) }
            }
            .frame(width: area.size.width, height: area.size.height, alignment: .bottom)
        }
    }
}

private enum LessonPanelHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct LessonPanelCorners: Shape {
    func path(in rect: CGRect) -> Path {
        // iOS 16 用 UIKit 路径只裁顶部两个角，底边与阅读页保持齐平。
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: 25, height: 25)).cgPath)
    }
}

@MainActor
struct LessonReaderOptions: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var audio: LessonAudioPlayer
    @ObservedObject var preferences: TTSReadingPreferences
    @Binding var comfortable: Bool
    @ObservedObject var panels: LessonReaderPanels
    let lesson: LessonDetail
    let loopChanged: (LessonLoopMode) -> Void
    let settings: () -> Void
    // 原来的目录入口可以省略此参数；专项入口的开关必须与正文使用同一份临时状态。
    var entryBlindMode: Binding<Bool>? = nil
    var blindBinding: Binding<Bool> { entryBlindMode ?? $preferences.blindMode }

    // 只限定课文阅读面板的档位，听写等共享播放器的其他使用者仍有原来的档位。
    static let rates: [Float] = [0.75, 1, 1.25, 1.5, 2]
    private var canControlAudio: Bool { model.media != nil && audio.isReady }

    var body: some View {
        VStack(spacing: 0) {
            switch panels.active {
            case .sentences:
                ForEach(lesson.sentences.indices, id: \.self) { index in
                    Button { chooseSentence(index) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("第 \(index + 1) 句").bold()
                                // 盲听时不创建原文节点，辅助功能也不会读到原句。
                                if let detail = sentenceDetail(index) { Text(verbatim: detail).font(.footnote) }
                            }
                            Spacer()
                            if index == model.currentSentenceIndex { checkmark }
                        }.itemArea()
                    }
                    .accessibilityAddTraits(index == model.currentSentenceIndex ? .isSelected : [])
                }
            case .speed:
                ForEach(Self.rates, id: \.self) { rate in
                    Button {
                        panels.active = nil
                        // 同步回写账号本机朗读倍速偏好，让设置页与后续打开的课文保持一致。
                        preferences.readingSpeed = rate
                        audio.setRate(rate)
                    } label: {
                        HStack {
                            Text("\(rate.formatted())×")
                            Spacer()
                            if audio.rate == rate { checkmark }
                        }.itemArea()
                    }
                    .disabled(!canControlAudio)
                    .accessibilityAddTraits(audio.rate == rate ? .isSelected : [])
                }
            case .options:
                option("舒适排版", value: $comfortable)
                option("显示翻译", value: $preferences.showTranslation)
                option("盲听", value: blindBinding)
                // 用真实三态的名称呈现当前选择。布尔开关无法区分整篇循环和关闭。
                Button {
                    panels.active = nil
                    model.cycleLoopMode(autoNext: preferences.autoNext)
                    loopChanged(audio.loopMode)
                } label: {
                    HStack {
                        Text("循环模式")
                        Spacer()
                        Text(audio.loopMode.title)
                        Image(systemName: audio.loopMode.systemImage)
                    }.itemArea()
                }.disabled(!canControlAudio)
                Button { panels.active = .speed } label: {
                    HStack {
                        Text("朗读倍速")
                        Spacer()
                        Text("\(audio.rate.formatted())×")
                        Image(systemName: "chevron.right")
                    }.itemArea()
                }.disabled(!canControlAudio)
                Button { panels.active = nil; settings() } label: {
                    HStack {
                        Label("更多设置", systemImage: "gearshape")
                        Spacer()
                        Image(systemName: "chevron.right")
                    }.itemArea()
                }
            default: EmptyView()
            }
        }.buttonStyle(.plain)
    }

    private var checkmark: some View { Image(systemName: "checkmark").foregroundStyle(Tokens.Colors.primary) }

    // 盲听时连辅助文字也不传给视图，避免屏幕阅读器读出答案。
    func sentenceDetail(_ index: Int) -> String? {
        guard !blindBinding.wrappedValue, lesson.sentences.indices.contains(index) else { return nil }
        return lesson.sentences[index].text
    }

    func chooseSentence(_ index: Int) {
        guard panels.active == .sentences, lesson.sentences.indices.contains(index) else { return }
        panels.active = nil
        LessonPlayerControls.selectSentence(index, model: model, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
    }

    private func option(_ title: String, value: Binding<Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { value.wrappedValue }, set: { enabled in
            panels.active = nil
            value.wrappedValue = enabled
        }))
        .toggleStyle(AppToggleStyle()).itemArea()
    }
}

private extension View {
    func itemArea() -> some View {
        multilineTextAlignment(.leading).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 53, alignment: .leading).contentShape(Rectangle())
    }
}

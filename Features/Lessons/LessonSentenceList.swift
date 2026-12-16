import SwiftUI

/// 正文只负责排版与事件分发；面板状态及打开面板时的停音由外层阅读页管理。
@MainActor
struct LessonSentenceList: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    let lesson: LessonDetail
    let comfortable: Bool
    let lookupSelection: LessonLookupSelection?
    let onLookup: (LessonLookupSelection) -> Void
    let onPractice: (Int) -> Void
    let closeLookup: () -> Void

    var body: some View {
        // 句块间留 5pt，不插入分隔线或展开面板；打开练习不会改变正文高度。
        LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(Array(lesson.sentences.enumerated()), id: \.offset) { index, sentence in
                sentenceRow(sentence, index: index)
                    .id(index)
            }
        }
    }

    private func sentenceRow(_ sentence: LessonSentence, index: Int) -> some View {
        let current = model.currentSentenceIndex == index
        let presentation = LessonSentencePresentation(sentence: sentence, language: preferences.lessonLanguage)
        return LessonSentenceText(
            presentation: presentation, index: index,
            comfortable: comfortable, largeText: preferences.largeText,
            selectedWord: lookupSelection?.sentenceIndex == index ? lookupSelection?.word : nil,
            lookupIsPresented: lookupSelection != nil,
            selectSentence: { selectSentence(index) },
            lookup: { onLookup(LessonLookupSelection(sentenceIndex: index, word: $0)) },
            closeLookup: closeLookup
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        // 保留文本锚点；外侧留白和星标不能改变查词定位所使用的文字边界。
        .anchorPreference(key: LessonLookupAnchorKey.self, value: .bounds) { [index: $0] }
        .accessibilityIdentifier("lesson.sentence.\(index)")
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityHint(playbackHint(sentence))
        .accessibilityAction(named: "播放此句") { selectSentence(index) }
        // 左侧是 3pt 边线加 12pt 留白；右侧给星标预留完整的 44pt 命中区。
        .padding(.leading, 15)
        .padding(.trailing, Tokens.TabBar.minimumTouchSize)
        .padding(.vertical, comfortable ? 18 : 12)
        .frame(minHeight: Tokens.TabBar.minimumTouchSize + 4, alignment: .topLeading)
        .background {
            // 底层背景只接收留白点击，不给父容器加整行手势，避免单词或星同时触发选句。
            LessonSentenceBlockShape()
                .fill(current ? Tokens.Colors.surfaceBlue : .clear)
                .overlay(alignment: .leading) {
                    if current {
                        Rectangle().fill(Tokens.Colors.primary).frame(width: 3)
                            .allowsHitTesting(false)
                    }
                }
                .clipShape(LessonSentenceBlockShape())
                .contentShape(Rectangle())
                .onTapGesture { selectSentence(index) }
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) {
            LessonSentencePracticeButton(index: index, current: current) {
                // 手柄的透明区域有可能延伸到星标左缘。查词已经打开时只关闭，不切换面板。
                if lookupSelection != nil { closeLookup() } else { onPractice(index) }
            }
                .padding(.top, 4)
                .contextMenu {
                    // 保留原星标长按菜单；短按仅回调练习，不在此处停止声音。
                    if model.media == nil {
                        Button {
                            model.readSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext)
                        } label: {
                            Label("朗读此句", systemImage: "speaker.wave.2")
                        }
                        .disabled(!model.reading.configured || model.isLoadingAudio || model.audioErrorMessage != nil)
                    }
                }
        }
        .background {
            // 上报当前句包含上下留白的完整行高，外层据此把超高句定位到句首。
            GeometryReader { geometry in
                Color.clear.preference(key: LessonCurrentHeightKey.self, value: current ? geometry.size.height : 0)
            }
        }
    }

    private func selectSentence(_ index: Int) {
        // 查词开启时本次正文点击只关闭；下一次点击才进入原有选句业务。
        if lookupSelection != nil { closeLookup() }
        else { model.selectSentence(index, lookAhead: preferences.lookAhead, autoNext: preferences.autoNext) }
    }

    private func playbackHint(_ sentence: LessonSentence) -> String {
        if model.media != nil && sentence.hasTiming { return "跳转到此句播放" }
        if model.media == nil && model.reading.configured && !model.isLoadingAudio && model.audioErrorMessage == nil {
            return "朗读此句并记录阅读位置"
        }
        return "记录阅读位置"
    }
}

/// 标签内声明完整矩形命中区；内圈只作装饰，不增加宽度，也不拦截触摸。
struct LessonSentencePracticeButton: View {
    let index: Int
    let current: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "sparkle")
                .font(.system(size: 20))
                .foregroundStyle(Tokens.Colors.primary)
                .frame(width: Tokens.TabBar.minimumTouchSize, height: Tokens.TabBar.minimumTouchSize)
                .background {
                    if current {
                        Circle().fill(Tokens.Colors.background).padding(4)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(index + 1) 句单句功能")
        .accessibilityIdentifier("lesson.actions.\(index)")
    }
}

/// iOS 16 没有 UnevenRoundedRectangle，用路径表达左侧 4pt、右侧 12pt 圆角。
private struct LessonSentenceBlockShape: Shape {
    func path(in rect: CGRect) -> Path {
        let left = min(CGFloat(4), min(rect.width, rect.height) / 2)
        let right = min(CGFloat(12), min(rect.width, rect.height) / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + left, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - right, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + right), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - right))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - right, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + left, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - left), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + left))
        path.addQuadCurve(to: CGPoint(x: rect.minX + left, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

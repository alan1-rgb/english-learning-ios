import SwiftUI

/// 页头放在正文滚动区外：上排负责导航，下排工具按剩余宽度换行。
/// 偏好面板和成功提示由父页面展示，这里只把用户操作通过回调交出去。
@MainActor
struct LessonHeaderView: View {
    // 随当前页面的外观选色，避免系统深色与手动选择的深蓝外观混用。
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    // 舒适排版属于阅读页面的独立状态，不能用账号的“大字号”偏好代替。
    @Binding var comfortable: Bool
    let openDictation: () -> Void
    let openOptions: () -> Void
    let onCompleted: () -> Void
    // 原来的目录入口可以省略此参数；专项入口的开关必须与正文使用同一份临时状态。
    var entryBlindMode: Binding<Bool>? = nil
    var blindBinding: Binding<Bool> { entryBlindMode ?? $preferences.blindMode }
    @Environment(\.dismiss) private var dismiss

    // 可见标题和 VoiceOver 使用同一份状态文案。模型会先把 completed 改为 true，
    // 再提交网络请求，因此“保存中”和“重试保存”必须优先于“已完成”。
    var completionTitle: String {
        if model.isSavingCompletion { return "保存中…" }
        if model.completionErrorMessage != nil { return "重试保存" }
        return model.completed ? "已完成" : "完成"
    }

    var completionAvailable: Bool {
        guard model.isActive, !model.isLoading, !model.isSavingCompletion,
              let lesson = model.lesson,
              lesson.sentences.indices.contains(model.currentSentenceIndex) else { return false }
        return !model.completed || model.completionErrorMessage != nil
    }

    var dictationAvailable: Bool {
        guard !model.isLoading, let lesson = model.lesson else { return false }
        // 盲听只影响正文显示；空课和不支持听写的版本仍沿用原来的入口限制。
        return !lesson.sentences.isEmpty && (1...100).contains(lesson.version)
    }

    var languageTitle: String {
        preferences.lessonLanguage == .english ? "英文" : preferences.lessonLanguage.title
    }

    /// 只有这个手动入口才发成功通知；自动播放到末句不会触发完成 toast。
    /// 前置检查与模型一致，防止重复点击或无有效课文时，模型直接返回却被误报成功。
    func completeManually() async {
        guard completionAvailable else { return }
        await model.markCompleted()
        guard !Task.isCancelled, model.isActive, model.completed,
              !model.isSavingCompletion, model.completionErrorMessage == nil else { return }
        onCompleted()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.backward")
                        .frame(width: 48)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("返回")
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("lesson.header.back")

                // 左右两格始终同宽，所以标题以整个页面为中心。允许自然换行，
                // fixedSize 只保留完整高度，不申请无限宽度，也不把长课名截成省略号。
                Text(model.lesson?.title ?? "课文")
                    .designFont(16 * 1.06, relativeTo: .headline, weight: .semibold)
                    .foregroundStyle(palette.textPrimary.color)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("lesson.header.title")

                Button(action: openOptions) {
                    Image(systemName: "ellipsis")
                        .frame(width: 48)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .disabled(model.lesson == nil)
                .accessibilityLabel("阅读偏好")
                .accessibilityIdentifier("lesson.header.options")
            }
            .frame(minHeight: 48)
            .padding(.horizontal, 12)

            LessonHeaderFlowLayout(spacing: 4) {
                Menu {
                    Picker("课文语言", selection: $preferences.lessonLanguage) {
                        ForEach(LessonReadingLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                } label: {
                    toolLabel(languageTitle, selected: preferences.lessonLanguage == .bilingual)
                }
                .accessibilityLabel("课文语言")
                .accessibilityValue(preferences.lessonLanguage.title)
                .accessibilityIdentifier("lesson.language")

                Button(action: openDictation) {
                    HStack(spacing: 4) {
                        Image(systemName: "headphones").font(.system(size: 16))
                        Text("听写").designFont(16 * 0.9, relativeTo: .subheadline)
                    }.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                    .disabled(!dictationAvailable)
                    .accessibilityIdentifier("lesson.dictation.open")

                Button { blindBinding.wrappedValue.toggle() } label: {
                    toolLabel(blindBinding.wrappedValue ? "退出盲听" : "盲听", selected: blindBinding.wrappedValue)
                }
                .accessibilityValue(blindBinding.wrappedValue ? "开" : "关")
                .accessibilityIdentifier("reading.blindMode")

                Button { comfortable.toggle() } label: {
                    toolLabel(comfortable ? "紧凑" : "舒适", selected: comfortable)
                }
                .accessibilityValue(comfortable ? "舒适排版" : "紧凑排版")
                .accessibilityIdentifier("reading.comfortable")

                Button { Task { await completeManually() } } label: {
                    toolLabel(completionTitle, selected: model.completed && model.completionErrorMessage == nil)
                }
                .disabled(!completionAvailable)
                .accessibilityLabel(completionTitle)
                .accessibilityIdentifier("lesson.markCompleted")
            }
            .padding(.horizontal, 12)
            .accessibilityIdentifier("lesson.header.tools")
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accentText.color)
        .background(palette.background.color)
        .accessibilityIdentifier("lesson.header")
    }

    /// 标签保留至少 44pt 点击区域；极大字号下允许按钮内部换行，避免单个工具撑出屏幕。
    private func toolLabel(_ title: String, selected: Bool = false) -> some View {
        Text(title)
            .designFont(16 * 0.9, relativeTo: .subheadline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44)
            .background(selected ? palette.surfaceBlue.color : .clear,
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
    }
}

/// iOS 16 的 Layout 可直接测量子视图，无须 GeometryReader 或异步回写高度。
/// 顺序保持为语言、听写、盲听、舒适、完成；一行放不下时，把整个按钮移到下一行。
struct LessonHeaderFlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = measuredSizes(subviews, width: proposal.width)
        let width = proposal.width ?? sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, sizes.count - 1))
        return arrangement(sizes: sizes, width: width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // 测量和摆放共用相同算法与宽度，避免“计算两行、实际摆了三行”的裁切。
        let sizes = measuredSizes(subviews, width: bounds.width)
        var positions = arrangement(sizes: sizes, width: bounds.width).origins
        // 先按最小间距分行，再把每一行的剩余宽度均分到按钮之间。最后一项贴右，单项保持靠左。
        var first = 0
        while first < sizes.count {
            var last = first
            while last + 1 < sizes.count && positions[last + 1].y == positions[first].y { last += 1 }
            if last > first {
                let extra = max(0, bounds.width - positions[last].x - sizes[last].width) / CGFloat(last - first)
                for index in first...last { positions[index].x += CGFloat(index - first) * extra }
            }
            first = last + 1
        }
        for index in subviews.indices {
            subviews[index].place(at: CGPoint(x: bounds.minX + positions[index].x,
                                             y: bounds.minY + positions[index].y),
                                  anchor: .topLeading,
                                  proposal: ProposedViewSize(width: sizes[index].width, height: sizes[index].height))
        }
    }

    private func measuredSizes(_ subviews: Subviews, width: CGFloat?) -> [CGSize] {
        subviews.map { subview in
            let ideal = subview.sizeThatFits(.unspecified)
            guard let width = width, ideal.width > width else { return ideal }
            // 按钮比整行还宽时重新按行宽测量，让文字增高而非伸到屏幕外。
            return subview.sizeThatFits(ProposedViewSize(width: max(0, width), height: nil))
        }
    }

    /// 这里使用实际按钮尺寸计算位置；测试也可传入不同字号的尺寸来验证换行边界。
    func arrangement(sizes: [CGSize], width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for size in sizes {
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (origins, CGSize(width: max(0, width), height: y + rowHeight))
    }
}

import SwiftUI

/// 头部只有标题行和工具行；保存失败等临时提示由课文页另行显示，避免正常状态占用正文高度。
@MainActor
struct LessonHeaderView: View {
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    let lesson: LessonDetail
    let courseTitle: String
    let openDictation: () -> Void

    // 可见标题和 VoiceOver 使用同一份状态文案；本地 completed 为 true 也可能尚未同步成功。
    // 因此保存中、保存失败的优先级必须高于“已完成”，避免向用户误报服务器保存结果。
    var completionTitle: String {
        if model.isSavingCompletion { return "保存中…" }
        if model.completionErrorMessage != nil { return "重试保存" }
        return model.completed ? "已完成" : "标记完成"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
            HStack(spacing: Tokens.Spacing.xs) {
                // 标题和册名共享剩余宽度，各自最多一行；长文本不会把右侧完成按钮挤出屏幕。
                VStack(alignment: .leading, spacing: 0) {
                    Text(lesson.title)
                        .designFont(Tokens.Typography.titleExtraSmall.size, relativeTo: .headline, weight: .semibold)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("lesson.header.title")
                    Text("\(courseTitle) · 版本 \(lesson.version)")
                        .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    // 仍调用原来的保存入口，模型负责立即提交、防止重复请求和保留失败重试状态。
                    Task { await model.markCompleted() }
                } label: {
                    LessonChipLabel(
                        title: completionTitle,
                        systemImage: model.completed ? "checkmark.circle.fill" : "checkmark.circle",
                        isSelected: model.completed
                    )
                }
                .fixedSize(horizontal: true, vertical: false)
                .disabled(model.isLoading || model.isSavingCompletion || lesson.sentences.isEmpty ||
                          (model.completed && model.completionErrorMessage == nil))
                .accessibilityLabel(completionTitle)
                .accessibilityIdentifier("lesson.markCompleted")
            }
            LessonHeaderTools(preferences: preferences,
                              dictationAvailable: !preferences.blindMode && !lesson.sentences.isEmpty &&
                                  (1...100).contains(lesson.version),
                              openDictation: openDictation)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lesson.header")
    }
}

/// 这里只描述界面上的四个布尔开关，不新增持久化字段，也不缓存偏好值。
/// keyPath 指向现有对象属性，设置页修改同一对象后，chip 会随 ObservedObject 自动刷新。
enum LessonPreferenceChip: String, CaseIterable, Identifiable {
    case largeText, showTranslation, autoNext, blindMode

    var id: String { rawValue }
    var title: String {
        switch self {
        case .largeText: return "大字"
        case .showTranslation: return "译文"
        case .autoNext: return "自动"
        case .blindMode: return "盲听"
        }
    }
    var accessibilityLabel: String {
        switch self {
        case .largeText: return "大字号"
        case .showTranslation: return "显示译文"
        case .autoNext: return "自动下一句"
        case .blindMode: return "盲听模式"
        }
    }
    @MainActor var keyPath: ReferenceWritableKeyPath<TTSReadingPreferences, Bool> {
        switch self {
        case .largeText: return \.largeText
        case .showTranslation: return \.showTranslation
        case .autoNext: return \.autoNext
        case .blindMode: return \.blindMode
        }
    }
}

@MainActor
struct LessonHeaderTools: View {
    @ObservedObject var preferences: TTSReadingPreferences
    let dictationAvailable: Bool
    let openDictation: () -> Void

    /// Binding 每次读取当前偏好；尤其 showTranslation 是语言枚举的映射，不能复制成独立 State。
    func binding(for chip: LessonPreferenceChip) -> Binding<Bool> {
        Binding(get: { preferences[keyPath: chip.keyPath] },
                set: { preferences[keyPath: chip.keyPath] = $0 })
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Tokens.Spacing.xs) {
                Menu {
                    Picker("课文语言", selection: $preferences.lessonLanguage) {
                        ForEach(LessonReadingLanguage.allCases) { language in
                            Text(language.title).tag(language)
                        }
                    }
                } label: {
                    LessonChipLabel(title: preferences.lessonLanguage.title, systemImage: "chevron.down",
                                    isSelected: preferences.lessonLanguage == .bilingual)
                }
                .accessibilityLabel("课文语言")
                .accessibilityValue(preferences.lessonLanguage.title)
                .accessibilityIdentifier("lesson.language")
                Button(action: openDictation) {
                    LessonChipLabel(title: "听写", systemImage: "headphones", isSelected: false)
                }
                // 盲听时保留工具位置但禁用入口，延续原来隐藏听写入口、不泄露原句的约束。
                .disabled(!dictationAvailable)
                .accessibilityIdentifier("lesson.dictation.open")
                ForEach(LessonPreferenceChip.allCases) { chip in
                    Toggle(chip.title, isOn: binding(for: chip))
                        .toggleStyle(LessonChipToggleStyle())
                        .accessibilityLabel(chip.accessibilityLabel)
                        .accessibilityIdentifier("reading.\(chip.rawValue)")
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lesson.header.tools")
    }
}

/// 标签自身负责蓝底/描边，Button、Menu、Toggle 和句操作 Tab 共享相同外观。
/// 可视胶囊保持紧凑，外层仍保留 44pt 点击高度；横向滚动承担窄屏和辅助大字体的溢出。
struct LessonChipLabel: View {
    let title: String
    var systemImage: String? = nil
    let isSelected: Bool

    var body: some View {
        HStack(spacing: Tokens.Spacing.xxs) {
            if let systemImage = systemImage { Image(systemName: systemImage) }
            Text(title)
        }
        .modifier(LessonChipAppearance(isSelected: isSelected))
    }
}

/// 同一外观修饰器也能接收 Toggle 提供的 label，避免两份胶囊样式以后发生偏差。
private struct LessonChipAppearance: ViewModifier {
    let isSelected: Bool
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .designFont(Tokens.Typography.footnoteSize, relativeTo: .footnote, weight: .semibold)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, Tokens.Spacing.sm)
            .padding(.vertical, Tokens.Spacing.xxs)
            .foregroundStyle(isSelected ? Tokens.Colors.onPrimary : Tokens.Colors.primary)
            .background(isSelected ? Tokens.Colors.primary : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(Tokens.Colors.primary, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.6)
            .frame(minHeight: Tokens.TabBar.minimumTouchSize)
            .contentShape(Rectangle())
    }
}

/// 自定义 Toggle 只改变外观；点击仍直接更新传入的 Binding，VoiceOver 同时读出开关状态。
private struct LessonChipToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .modifier(LessonChipAppearance(isSelected: configuration.isOn))
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "开" : "关")
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

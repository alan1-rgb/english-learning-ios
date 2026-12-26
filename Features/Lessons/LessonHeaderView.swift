import SwiftUI

/// 课文页顶栏只保留返回、标题、正文模式、当前句练习和四项阅读菜单。
/// 课文模型由父页面共享，切课动作也交回父页面，确保旧页先停播再切换导航状态。
@MainActor
struct LessonHeaderView: View {
    @Environment(\.appPalette) private var palette
    @ObservedObject var model: LessonModel
    @ObservedObject var preferences: TTSReadingPreferences
    @ObservedObject var navigation: LessonNavigationModel
    let courseTitle: String
    let openPractice: () -> Void
    let openPrevious: () -> Void
    let openNext: () -> Void
    @Binding var blindMode: Bool
    let undoCompletion: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var lessonNumber: Int? {
        navigation.lessons.firstIndex(where: { $0.id == model.lessonId }).map { $0 + 1 }
    }

    private var progress: CGFloat {
        let total = model.lesson?.sentences.count ?? 0
        guard total > 0 else { return 0 }
        return CGFloat(model.currentSentenceIndex + 1) / CGFloat(total)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.backward")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("返回")
                .accessibilityIdentifier("lesson.header.back")

                VStack(spacing: 1) {
                    Text(model.lesson?.title ?? "课文")
                        .designFont(16, relativeTo: .headline, weight: .semibold)
                        .lineLimit(2).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("lesson.header.title")
                    Text(subtitle)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(palette.textSecondary.color)
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .accessibilityIdentifier("lesson.header.subtitle")
                }
                .frame(maxWidth: .infinity)

                Button(action: cycleLanguage) {
                    Text("A文").font(.system(size: 15, weight: .semibold))
                        .frame(width: 42, height: 44).contentShape(Rectangle())
                }
                .disabled(model.lesson == nil)
                .accessibilityLabel("课文显示语言")
                .accessibilityValue(preferences.lessonLanguage.title)
                .accessibilityHint("循环切换双语、仅英文和仅译文")
                .accessibilityIdentifier("lesson.language")

                Button(action: openPractice) {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .disabled(!hasCurrentSentence)
                .accessibilityLabel("当前句练习")
                .accessibilityIdentifier("lesson.practice.open")

                Menu {
                    Button { Task { await model.markCompleted(model.completionErrorMessage == nil ? !model.completed : model.completionTarget) } } label: {
                        if model.completed {
                            Label(completionLabel, systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("标记完成")
                        }
                    }
                    .disabled(!canChangeCompletion)
                    Toggle("盲听", isOn: $blindMode)
                    .disabled(model.lesson == nil)
                    Button(action: openPrevious) { Label("上一课", systemImage: "chevron.up") }
                        .disabled(navigation.previous == nil)
                    Button(action: openNext) { Label("下一课", systemImage: "chevron.down") }
                        .disabled(navigation.next == nil)
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .disabled(model.lesson == nil)
                .accessibilityLabel("更多")
                .accessibilityIdentifier("lesson.header.more")
            }
            .padding(.horizontal, 6)
            .frame(minHeight: 50)

            GeometryReader { bounds in
                Rectangle().fill(palette.primaryFill.color)
                    .frame(width: max(0, bounds.size.width * progress), height: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 2)
            .background(palette.textPrimary.color.opacity(0.08))
            .accessibilityLabel("课文进度")
            .accessibilityValue("第 \(model.lesson == nil ? 0 : model.currentSentenceIndex + 1) 句，共 \(model.lesson?.sentences.count ?? 0) 句")
            .accessibilityIdentifier("lesson.header.progress")

            if model.showsCompletionUndo {
                HStack(spacing: 8) {
                    Label("已标记完成", systemImage: "checkmark.circle.fill")
                    Button("撤销", action: undoCompletion)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("lesson.completion.undo")
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.primaryFill.color)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(palette.surfaceBlue.color, in: Capsule())
                .padding(.vertical, 5)
                .transition(.opacity)
                .accessibilityIdentifier("lesson.completion.confirmation")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.accentText.color)
        .background(palette.background.color)
        .accessibilityIdentifier("lesson.header")
    }

    private var subtitle: String {
        [lessonNumber.map { "第 \($0) 课" }, courseTitle.isEmpty ? nil : courseTitle]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var hasCurrentSentence: Bool {
        model.lesson?.sentences.indices.contains(model.currentSentenceIndex) == true
    }

    private var canChangeCompletion: Bool {
        model.isActive && !model.isLoading && !model.isSavingCompletion && hasCurrentSentence
    }

    private var completionLabel: String {
        let time = model.completedAt?.formatted(date: .abbreviated, time: .shortened) ?? "时间未知"
        return "已完成 · \(time)"
    }

    /// A文 按钮直接修改同一份账号偏好，点击顺序固定为双语、原文、译文、双语。
    func cycleLanguage() {
        switch preferences.lessonLanguage {
        case .bilingual: preferences.lessonLanguage = .english
        case .english: preferences.lessonLanguage = .translation
        case .translation: preferences.lessonLanguage = .bilingual
        }
    }
}

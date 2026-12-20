import SwiftUI

/// 语法详情页：上方呈现分类胶囊、标题与讲解/例句/易错点，下方采用原型同款的“单题聚焦练习卡片”。
/// 数据加载、版本冲突刷新与提交幂等确认仍全部由 GrammarDetailModel 负责。
@MainActor
struct GrammarDetailView: View {
    @StateObject private var model: GrammarDetailModel
    /// 本地记录当前聚焦的练习题下标；当存在未确认提交时由 GrammarExercisePager 自动锁定对应题。
    @State private var currentExerciseIndex = 0
    let onAttemptSaved: () async -> Void

    init(pointId: String, service: GrammarService, onAttemptSaved: @escaping () async -> Void) {
        _model = StateObject(wrappedValue: GrammarDetailModel(pointId: pointId, service: service))
        self.onAttemptSaved = onAttemptSaved
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Spacing.md) {
                if let notice = model.notice {
                    Text(notice)
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                        .foregroundStyle(Tokens.Colors.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .speakerCard()
                        .accessibilityIdentifier("grammar.detail.notice")
                }

                if let message = model.errorMessage {
                    errorCard(message)
                }

                if model.isLoading {
                    ProgressView("正在读取语法详情…")
                        .progressViewStyle(AppProgressViewStyle())
                }

                if model.pendingExerciseId != nil {
                    Text("本次答案确认前暂不能修改、切题或再次作答，以免重复记录成绩。")
                        .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .footnote)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }

                if let point = model.point {
                    overviewCard(point)
                    knowledgeCard(point)
                    practiceSection(point)
                }
            }
            .padding(.horizontal, Tokens.Spacing.md)
            .padding(.top, Tokens.Spacing.xs)
            .padding(.bottom, Tokens.Spacing.md)
        }
        .background(Tokens.Colors.background)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .tint(Tokens.Colors.primary)
        .designFont(Tokens.Typography.bodyTextMedium.size, relativeTo: .body)
        .navigationTitle("语法详情")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .task { await model.loadIfNeeded() }
        // 题目列表变化或出现待确认提交时，及时同步并钳制当前题号，避免越界或停在无关题目。
        .onChange(of: model.pendingExerciseId) { _ in syncExerciseIndex() }
        .onChange(of: model.point?.exercises.map(\.id) ?? []) { _ in syncExerciseIndex() }
    }

    /// 语法点概览卡：用 Speaker 浅蓝胶囊展示所属分类，下方用加粗大标题突出语法点名称。
    private func overviewCard(_ point: GrammarPoint) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.xs) {
            Text(point.category)
                .designFont(Tokens.Typography.captionSize, relativeTo: .caption, weight: .semibold)
                .foregroundStyle(Tokens.Colors.primary)
                .padding(.horizontal, Tokens.Spacing.sm)
                .padding(.vertical, Tokens.Spacing.xxs)
                .background(Tokens.Colors.surfaceBlue, in: Capsule())

            Text(point.title)
                .designFont(Tokens.Typography.titleMedium.size, relativeTo: .title2, weight: .bold)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    /// 讲解、例句与易错点内容卡：复用 LearningContentSection，并把译文改用高对比度 textTertiary。
    private func knowledgeCard(_ point: GrammarPoint) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.md) {
            contentSection("讲解") {
                Text(point.explanation ?? "暂无讲解")
            }

            Rectangle().fill(Tokens.Colors.border).frame(height: 1)

            contentSection("例句") {
                if point.examples.isEmpty {
                    Text("暂无例句")
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
                // 例句没有服务端 ID，按数组位置标识，同样的句子出现两次也能完整显示。
                ForEach(Array(point.examples.enumerated()), id: \.offset) { _, example in
                    VStack(alignment: .leading, spacing: Tokens.Spacing.xxs) {
                        Text(example.text)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                        Text(example.translation ?? "暂无译文")
                            .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
            }

            Rectangle().fill(Tokens.Colors.border).frame(height: 1)

            contentSection("易错点") {
                Text(point.commonMistakes ?? "暂无易错点")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
    }

    /// 练习区：默认一次聚焦展示 1 道题目卡片（对齐原型单题节奏），多题时支持顶部及答后切换。
    @ViewBuilder
    private func practiceSection(_ point: GrammarPoint) -> some View {
        Text("练习")
            .designFont(Tokens.Typography.titleSmall.size, relativeTo: .title3, weight: .semibold)
            .padding(.horizontal, Tokens.Spacing.xxs)

        if point.exercises.isEmpty {
            Text("暂无练习")
                .foregroundStyle(Tokens.Colors.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .speakerCard()
        } else {
            let activeIndex = GrammarExercisePager.resolvedIndex(
                current: currentExerciseIndex,
                exercises: point.exercises,
                pendingExerciseId: model.pendingExerciseId
            )
            let exercise = point.exercises[activeIndex]
            let canSwitch = GrammarExercisePager.canSwitch(
                total: point.exercises.count,
                pendingExerciseId: model.pendingExerciseId,
                submittingId: model.submittingId
            )

            // 使用 .id(exercise.id) 让切换题目时，每道题的“答题历史”折叠状态彼此独立。
            GrammarExerciseView(
                model: model,
                exercise: exercise,
                exerciseIndex: activeIndex,
                totalExercises: point.exercises.count,
                canSwitchExercise: canSwitch,
                onSelectExercise: { newIndex in
                    currentExerciseIndex = newIndex
                },
                onAttemptSaved: onAttemptSaved
            )
            .id(exercise.id)
        }
    }

    /// 错误提示与恢复按钮卡：有待确认提交时提供“确认上次提交”，否则提供“重试加载”。
    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.sm) {
            Text(message)
                .designFont(Tokens.Typography.bodyTextSmall.size, relativeTo: .subheadline)
                .foregroundStyle(Tokens.Colors.error)
            if model.pendingExerciseId != nil {
                Button {
                    Task {
                        if await model.retryPending() { await onAttemptSaved() }
                    }
                } label: {
                    Text("确认上次提交").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appPrimary)
                .disabled(model.submittingId != nil || model.isLoading)
            } else {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Text("重试加载").frame(maxWidth: .infinity)
                }
                .buttonStyle(.appSecondary)
                .disabled(!model.canRefresh)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .speakerCard()
        .accessibilityIdentifier("grammar.detail.error")
    }

    /// 将本地题号同步为 GrammarExercisePager 校验后的安全值。
    private func syncExerciseIndex() {
        let exercises = model.point?.exercises ?? []
        currentExerciseIndex = GrammarExercisePager.resolvedIndex(
            current: currentExerciseIndex,
            exercises: exercises,
            pendingExerciseId: model.pendingExerciseId
        )
    }

    /// 长讲解保持自然换行与文字选择；不把服务端字符串当作 HTML 或自行缩略。
    private func contentSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        // 复用共用组件，与课文内嵌讲解保持同一套标题、间距和文字选择行为。
        LearningContentSection(title, content: content)
    }
}
